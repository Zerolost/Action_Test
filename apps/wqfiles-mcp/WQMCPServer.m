#import "WQMCPServer.h"
#import <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif
#import <Security/Security.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <limits.h>
#import <net/if.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <string.h>
#import <time.h>
#import <unistd.h>

static NSString *const WQMCPTokenService = @"WQFiles.MCP";
static NSString *const WQMCPTokenAccount = @"bearer";
static NSString *const WQMCPTokenPreference = @"WQMCPBearerFallback";
static const NSUInteger WQMCPHeaderLimit = 16384;
static const unsigned long long WQMCPBodyLimit = 2 * 1024 * 1024;
static const NSUInteger WQMCPConnectionLimit = 8;
static const double WQMCPRequestTimeout = 12.0;
static const double WQMCPResponseTimeout = 8.0;

@interface WQMCPListener : NSObject
@property (nonatomic) int descriptor;
@property (nonatomic, strong, nullable) dispatch_source_t source;
@property (nonatomic, copy) NSString *address;
@end

@implementation WQMCPListener
@end

static NSString *WQMCPReadToken(void)
{
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                            (__bridge id)kSecAttrService: WQMCPTokenService,
                            (__bridge id)kSecAttrAccount: WQMCPTokenAccount,
                            (__bridge id)kSecReturnData: @YES,
                            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne};
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return nil;
    NSData *data = CFBridgingRelease(result);
    if (![data isKindOfClass:NSData.class]) return nil;
    NSString *value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (value.length != 43) return nil;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"];
    return [value rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound ? value : nil;
}

static BOOL WQMCPWriteToken(NSString *value)
{
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                            (__bridge id)kSecAttrService: WQMCPTokenService,
                            (__bridge id)kSecAttrAccount: WQMCPTokenAccount};
    NSDictionary *update = @{(__bridge id)kSecValueData: data};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        item[(__bridge id)kSecValueData] = data;
        item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
        if (status == errSecDuplicateItem)
            status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
    }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:WQMCPTokenPreference];
    return status == errSecSuccess;
}

static NSString *WQMCPNewToken(void)
{
    uint8_t bytes[32] = {0};
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof bytes, bytes) != errSecSuccess) return nil;
    NSData *data = [NSData dataWithBytes:bytes length:sizeof bytes];
    NSString *base64 = [data base64EncodedStringWithOptions:0];
    return [[[base64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
             stringByReplacingOccurrencesOfString:@"/" withString:@"_"]
            stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

static NSString *WQMCPWiFiAddress(void)
{
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return nil;
    NSString *wifi = nil;
    for (struct ifaddrs *item = interfaces; item; item = item->ifa_next) {
        if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET || !item->ifa_name || strcmp(item->ifa_name, "en0") != 0) continue;
        if (!(item->ifa_flags & IFF_UP) || !(item->ifa_flags & IFF_RUNNING) || (item->ifa_flags & IFF_LOOPBACK)) continue;
        struct in_addr address = ((struct sockaddr_in *)item->ifa_addr)->sin_addr;
        uint32_t hostAddress = ntohl(address.s_addr);
        if (hostAddress == INADDR_ANY || (hostAddress >> 24) == 127 || (hostAddress >> 16) == 0xA9FE ||
            (hostAddress >> 28) == 0xE || hostAddress == UINT32_MAX) continue;
        char text[INET_ADDRSTRLEN] = {0};
        if (inet_ntop(AF_INET, &address, text, sizeof text)) wifi = @(text);
        if (wifi) break;
    }
    freeifaddrs(interfaces);
    return wifi;
}

static int WQMCPOpenListener(NSString *address, uint16_t port)
{
    int descriptor = socket(AF_INET, SOCK_STREAM, 0);
    if (descriptor < 0) return -1;
    int one = 1;
    setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    struct sockaddr_in endpoint = {0};
    endpoint.sin_len = sizeof endpoint;
    endpoint.sin_family = AF_INET;
    endpoint.sin_port = htons(port);
    if (inet_pton(AF_INET, address.UTF8String, &endpoint.sin_addr) != 1 || endpoint.sin_addr.s_addr == htonl(INADDR_ANY) ||
        bind(descriptor, (struct sockaddr *)&endpoint, sizeof endpoint) != 0 || listen(descriptor, 16) != 0) {
        close(descriptor);
        return -1;
    }
    int flags = fcntl(descriptor, F_GETFL, 0);
    if (flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != 0) {
        close(descriptor);
        return -1;
    }
    return descriptor;
}

static double WQMCPMonotonicSeconds(void)
{
    struct timespec now = {0};
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec + (double)now.tv_nsec / 1000000000.0;
}

static BOOL WQMCPWaitForSocket(int descriptor, short events, double deadline)
{
    for (;;) {
        double remaining = deadline - WQMCPMonotonicSeconds();
        if (remaining <= 0) return NO;
        double milliseconds = remaining * 1000.0;
        int timeout = milliseconds >= INT_MAX ? INT_MAX : MAX(1, (int)milliseconds + 1);
        struct pollfd item = {.fd = descriptor, .events = events, .revents = 0};
        int result = poll(&item, 1, timeout);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return NO;
        if (item.revents & (events | POLLHUP | POLLERR | POLLNVAL)) return YES;
    }
}

@interface WQMCPServer ()
@property (nonatomic, readwrite, getter=isRunning) BOOL running;
@property (nonatomic, readwrite) NSString *token;
@property (nonatomic, readwrite, nullable) NSString *loopbackURL;
@property (nonatomic, readwrite, nullable) NSString *lanURL;
@property (nonatomic, strong) NSMutableArray<WQMCPListener *> *listeners;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *clients;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) dispatch_semaphore_t connectionSlots;
@property (nonatomic, strong) dispatch_group_t listenerGroup;
@property (nonatomic) BOOL stopping;
@property (nonatomic) BOOL tokenPersisted;
@property (nonatomic) uint16_t port;
@property (nonatomic) NSUInteger generation;
#if TARGET_OS_IOS
@property (nonatomic) UIBackgroundTaskIdentifier backgroundTask;
#endif
- (BOOL)installListener:(WQMCPListener *)listener;
- (void)acceptFromDescriptor:(int)descriptor localAddress:(NSString *)localAddress;
- (void)handleClient:(int)client localAddress:(NSString *)localAddress port:(uint16_t)port generation:(NSUInteger)generation
               tools:(NSArray<NSDictionary<NSString *, id> *> *)tools handler:(nullable WQMCPToolHandler)handler;
- (void)sendJSON:(int)client status:(NSInteger)status object:(NSDictionary<NSString *, id> *)object version:(nullable NSString *)version deadline:(double)deadline;
- (void)sendStatus:(int)client code:(NSInteger)code message:(NSString *)message deadline:(double)deadline;
- (void)sendStatus:(int)client code:(NSInteger)code message:(NSString *)message allowPost:(BOOL)allowPost deadline:(double)deadline;
- (void)sendData:(NSData *)data to:(int)client deadline:(double)deadline;
- (void)enteredBackground;
- (void)enteredForeground;
@end

@implementation WQMCPServer

@synthesize tools = _tools;
@synthesize toolHandler = _toolHandler;

- (NSArray<NSDictionary<NSString *, id> *> *)tools
{
    [self.lock lock];
    NSArray *value = [_tools copy];
    [self.lock unlock];
    return value;
}

- (void)setTools:(NSArray<NSDictionary<NSString *, id> *> *)tools
{
    [self.lock lock];
    _tools = [tools copy] ?: @[];
    [self.lock unlock];
}

- (WQMCPToolHandler)toolHandler
{
    [self.lock lock];
    WQMCPToolHandler value = [_toolHandler copy];
    [self.lock unlock];
    return value;
}

- (void)setToolHandler:(WQMCPToolHandler)toolHandler
{
    [self.lock lock];
    _toolHandler = [toolHandler copy];
    [self.lock unlock];
}

- (instancetype)init
{
    if ((self = [super init])) {
        _listeners = [NSMutableArray new];
        _clients = [NSMutableSet new];
        _lock = [NSLock new];
        _connectionSlots = dispatch_semaphore_create(WQMCPConnectionLimit);
        _listenerGroup = dispatch_group_create();
#if TARGET_OS_IOS
        _backgroundTask = UIBackgroundTaskInvalid;
#endif
        _tools = @[];
        NSString *storedToken = WQMCPReadToken();
        NSString *candidate = storedToken ?: WQMCPNewToken();
        _token = candidate ?: @"";
        _tokenPersisted = storedToken != nil || (candidate && WQMCPWriteToken(candidate));
        [NSUserDefaults.standardUserDefaults removeObjectForKey:WQMCPTokenPreference];
#if TARGET_OS_IOS
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredBackground)
                                                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredForeground)
                                                   name:UIApplicationWillEnterForegroundNotification object:nil];
#endif
    }
    return self;
}

- (BOOL)isRunning
{
    [self.lock lock];
    BOOL value = _running;
    [self.lock unlock];
    return value;
}

- (NSString *)token
{
    [self.lock lock];
    NSString *value = [_token copy];
    [self.lock unlock];
    return value;
}

- (NSString *)loopbackURL
{
    [self.lock lock];
    NSString *value = [_loopbackURL copy];
    [self.lock unlock];
    return value;
}

- (NSString *)lanURL
{
    [self.lock lock];
    NSString *value = [_lanURL copy];
    [self.lock unlock];
    return value;
}

- (NSString *)rotateToken
{
    NSString *candidate = WQMCPNewToken();
    if (!candidate) return self.token;
    [self.lock lock];
    if (WQMCPWriteToken(candidate)) {
        _token = candidate;
        _tokenPersisted = YES;
    }
    NSString *value = [_token copy];
    [self.lock unlock];
    return value;
}

- (BOOL)startAllowingLAN:(BOOL)allowLAN error:(NSString **)errorText
{
    [self.lock lock];
    if (_running) {
        if (!allowLAN) {
            NSArray<WQMCPListener *> *wifiListeners = [_listeners filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(WQMCPListener *listener, __unused NSDictionary *bindings) {
                return ![listener.address isEqualToString:@"127.0.0.1"];
            }]];
            [_listeners removeObjectsInArray:wifiListeners];
            _lanURL = nil;
            for (WQMCPListener *listener in wifiListeners) {
                if (listener.source) dispatch_source_cancel(listener.source);
                else close(listener.descriptor);
            }
            [self.lock unlock];
            return YES;
        }
        if (_lanURL.length) {
            [self.lock unlock];
            return YES;
        }
        NSString *lanAddress = WQMCPWiFiAddress();
        int lanFD = lanAddress ? WQMCPOpenListener(lanAddress, _port) : -1;
        if (lanFD < 0) {
            if (errorText) *errorText = @"Wi-Fi MCP could not bind to an active local network address.";
            [self.lock unlock];
            return NO;
        }
        WQMCPListener *lan = [WQMCPListener new];
        lan.descriptor = lanFD;
        lan.address = lanAddress;
        if (![self installListener:lan]) {
            close(lanFD);
            if (errorText) *errorText = @"The Wi-Fi MCP listener could not be initialized.";
            [self.lock unlock];
            return NO;
        }
        [_listeners addObject:lan];
        _lanURL = [NSString stringWithFormat:@"http://%@:%u/mcp", lanAddress, _port];
        [self.lock unlock];
        return YES;
    }
    if (_stopping) {
        if (errorText) *errorText = @"The MCP server is still shutting down.";
        [self.lock unlock];
        return NO;
    }
    if (!_tokenPersisted || _token.length < 40) {
        if (errorText) *errorText = @"A strong MCP bearer token could not be stored in the local Keychain.";
        [self.lock unlock];
        return NO;
    }
    NSString *lanAddress = allowLAN ? WQMCPWiFiAddress() : nil;
    NSString *failure = nil;
    for (uint16_t port = 18765; port < 18785; port++) {
        int localFD = WQMCPOpenListener(@"127.0.0.1", port);
        if (localFD < 0) continue;
        int lanFD = lanAddress ? WQMCPOpenListener(lanAddress, port) : -1;
        if (lanAddress && lanFD < 0) {
            close(localFD);
            failure = @"The MCP port could not be opened on both loopback and Wi-Fi.";
            continue;
        }
        WQMCPListener *local = [WQMCPListener new];
        local.descriptor = localFD;
        local.address = @"127.0.0.1";
        [_listeners addObject:local];
        _loopbackURL = [NSString stringWithFormat:@"http://127.0.0.1:%u/mcp", port];
        _lanURL = nil;
        if (lanFD >= 0) {
            WQMCPListener *lan = [WQMCPListener new];
            lan.descriptor = lanFD;
            lan.address = lanAddress;
            [_listeners addObject:lan];
            _lanURL = [NSString stringWithFormat:@"http://%@:%u/mcp", lanAddress, port];
        }
        _port = port;
        _generation++;
        _running = YES;
        BOOL installed = YES;
        for (WQMCPListener *listener in _listeners) {
            if (![self installListener:listener]) {
                installed = NO;
                break;
            }
        }
        if (installed) {
            [self.lock unlock];
            return YES;
        }
        _running = NO;
        _stopping = YES;
        NSArray<WQMCPListener *> *failedListeners = [_listeners copy];
        [_listeners removeAllObjects];
        _loopbackURL = nil;
        _lanURL = nil;
        [self.lock unlock];
        for (WQMCPListener *listener in failedListeners) {
            if (listener.source) dispatch_source_cancel(listener.source);
            else close(listener.descriptor);
        }
        __weak typeof(self) weakSelf = self;
        dispatch_group_notify(self.listenerGroup, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            WQMCPServer *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf.lock lock];
            strongSelf.stopping = NO;
            [strongSelf.lock unlock];
        });
        if (errorText) *errorText = @"The MCP listener could not be initialized.";
        return NO;
    }
    if (errorText) *errorText = failure ?: @"No local MCP port is available.";
    [self.lock unlock];
    return NO;
}

- (BOOL)installListener:(WQMCPListener *)listener
{
    dispatch_group_enter(self.listenerGroup);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)listener.descriptor, 0,
                                                       dispatch_queue_create("wq.mcp.accept", DISPATCH_QUEUE_SERIAL));
    if (!source) {
        dispatch_group_leave(self.listenerGroup);
        return NO;
    }
    listener.source = source;
    int descriptor = listener.descriptor;
    NSString *address = [listener.address copy];
    dispatch_group_t group = self.listenerGroup;
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        WQMCPServer *strongSelf = weakSelf;
        if (strongSelf) [strongSelf acceptFromDescriptor:descriptor localAddress:address];
    });
    dispatch_source_set_cancel_handler(source, ^{
        close(descriptor);
        dispatch_group_leave(group);
    });
    dispatch_resume(source);
    return YES;
}

- (void)acceptFromDescriptor:(int)descriptor localAddress:(NSString *)localAddress
{
    for (;;) {
        [self.lock lock];
        BOOL accepting = _running && !_stopping;
        [self.lock unlock];
        if (!accepting) return;
        struct sockaddr_storage peer = {0};
        socklen_t length = sizeof peer;
        int client = accept(descriptor, (struct sockaddr *)&peer, &length);
        if (client < 0) {
            if (errno == EINTR) continue;
            return;
        }
        if (dispatch_semaphore_wait(self.connectionSlots, DISPATCH_TIME_NOW) != 0) {
            shutdown(client, SHUT_RDWR);
            close(client);
            continue;
        }
        int one = 1;
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
        [self.lock lock];
        if (!_running || _stopping) {
            [self.lock unlock];
            shutdown(client, SHUT_RDWR);
            close(client);
            dispatch_semaphore_signal(self.connectionSlots);
            continue;
        }
        [_clients addObject:@(client)];
        uint16_t port = _port;
        NSUInteger generation = _generation;
        NSArray *tools = [_tools copy];
        WQMCPToolHandler handler = [_toolHandler copy];
        [self.lock unlock];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool {
                [self handleClient:client localAddress:localAddress port:port generation:generation tools:tools handler:handler];
                [self.lock lock];
                [self.clients removeObject:@(client)];
                [self.lock unlock];
                shutdown(client, SHUT_RDWR);
                close(client);
                dispatch_semaphore_signal(self.connectionSlots);
            }
        });
    }
}

- (void)handleClient:(int)client localAddress:(NSString *)localAddress port:(uint16_t)port generation:(NSUInteger)generation
               tools:(NSArray<NSDictionary<NSString *, id> *> *)tools handler:(WQMCPToolHandler)handler
{
    double deadline = WQMCPMonotonicSeconds() + WQMCPRequestTimeout;
    double responseDeadline = deadline + WQMCPResponseTimeout;
    NSMutableData *incoming = [NSMutableData data];
    uint8_t chunk[4096];
    NSData *delimiter = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange separator = NSMakeRange(NSNotFound, 0);
    while (incoming.length < WQMCPHeaderLimit) {
        if (!WQMCPWaitForSocket(client, POLLIN, deadline)) {
            [self sendStatus:client code:408 message:@"Request Timeout" deadline:responseDeadline];
            return;
        }
        ssize_t amount = recv(client, chunk, MIN(sizeof chunk, WQMCPHeaderLimit - incoming.length), MSG_DONTWAIT);
        if (amount < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (amount <= 0) return;
        [incoming appendBytes:chunk length:(NSUInteger)amount];
        separator = [incoming rangeOfData:delimiter options:0 range:NSMakeRange(0, incoming.length)];
        if (separator.location != NSNotFound) break;
    }
    if (separator.location == NSNotFound) {
        [self sendStatus:client code:431 message:@"Request Header Fields Too Large" deadline:responseDeadline];
        return;
    }
    NSInteger parseStatus = 400;
    WQMCPHTTPRequestHeaders *request = WQMCPParseHTTPRequestHeaders(incoming, &parseStatus);
    if (!request) {
        [self sendStatus:client code:parseStatus message:parseStatus == 413 ? @"Payload Too Large" :
            parseStatus == 431 ? @"Request Header Fields Too Large" : parseStatus == 417 ? @"Expectation Failed" : @"Bad Request" deadline:responseDeadline];
        return;
    }
    NSDictionary<NSString *, NSString *> *headers = request.headers;
    NSString *host = headers[@"host"];
    BOOL loopback = NO;
    if (!WQMCPHTTPHostMatchesListener(host, localAddress, port, &loopback)) {
        [self sendStatus:client code:421 message:@"Misdirected Request" deadline:responseDeadline];
        return;
    }
    NSString *origin = headers[@"origin"];
    if (origin && !WQMCPHTTPOriginMatchesHost(origin, host, loopback, port)) {
        [self sendStatus:client code:403 message:@"Forbidden" deadline:responseDeadline];
        return;
    }
    NSInteger routeStatus = WQMCPHTTPRouteStatus(request.method, request.target);
    if (routeStatus != 0) {
        [self sendStatus:client code:routeStatus message:routeStatus == 405 ? @"Method Not Allowed" : @"Not Found" allowPost:routeStatus == 405 deadline:responseDeadline];
        return;
    }
    [self.lock lock];
    BOOL requestActive = _running && !_stopping && _generation == generation;
    NSString *currentToken = [_token copy];
    [self.lock unlock];
    if (!requestActive) return;
    if (!WQMCPHTTPAuthorizationMatchesToken(headers[@"authorization"], currentToken)) {
        [self sendStatus:client code:401 message:@"Unauthorized" deadline:responseDeadline];
        return;
    }
    if (!WQMCPHTTPContentTypeIsJSON(headers[@"content-type"]) || headers[@"content-encoding"]) {
        [self sendStatus:client code:415 message:@"Unsupported Media Type" deadline:responseDeadline];
        return;
    }
    if (!WQMCPHTTPAcceptsJSON(headers[@"accept"])) {
        [self sendStatus:client code:406 message:@"Not Acceptable" deadline:responseDeadline];
        return;
    }
    if (!headers[@"content-length"]) {
        [self sendStatus:client code:411 message:@"Length Required" deadline:responseDeadline];
        return;
    }
    if (request.bodyLength > WQMCPBodyLimit || request.bodyLength > NSUIntegerMax - request.bodyOffset) {
        [self sendStatus:client code:413 message:@"Payload Too Large" deadline:responseDeadline];
        return;
    }
    NSUInteger frameLength = request.bodyOffset + (NSUInteger)request.bodyLength;
    if (incoming.length > frameLength) {
        [self sendStatus:client code:400 message:@"Bad Request" deadline:responseDeadline];
        return;
    }
    while (incoming.length < frameLength) {
        if (!WQMCPWaitForSocket(client, POLLIN, deadline)) {
            [self sendStatus:client code:408 message:@"Request Timeout" deadline:responseDeadline];
            return;
        }
        ssize_t amount = recv(client, chunk, MIN(sizeof chunk, frameLength - incoming.length), MSG_DONTWAIT);
        if (amount < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (amount <= 0) {
            [self sendStatus:client code:400 message:@"Bad Request" deadline:responseDeadline];
            return;
        }
        [incoming appendBytes:chunk length:(NSUInteger)amount];
    }
    if (WQMCPMonotonicSeconds() >= deadline) {
        [self sendStatus:client code:408 message:@"Request Timeout" deadline:responseDeadline];
        return;
    }
    NSString *protocolHeader = headers[@"mcp-protocol-version"];
    if (protocolHeader && ![WQMCPSupportedProtocolVersions() containsObject:protocolHeader]) {
        [self sendJSON:client status:400 object:@{@"jsonrpc": @"2.0", @"id": NSNull.null,
            @"error": @{@"code": @(-32600), @"message": @"Unsupported protocol version"}} version:nil deadline:responseDeadline];
        return;
    }
    NSData *body = [incoming subdataWithRange:NSMakeRange(request.bodyOffset, (NSUInteger)request.bodyLength)];
    NSError *jsonError = nil;
    id message = nil;
    @try {
        message = [NSJSONSerialization JSONObjectWithData:body options:NSJSONReadingFragmentsAllowed error:&jsonError];
    } @catch (__unused NSException *exception) {
        message = nil;
    }
    if (jsonError || !message) {
        [self sendJSON:client status:400 object:@{@"jsonrpc": @"2.0", @"id": NSNull.null,
            @"error": @{@"code": @(-32700), @"message": @"Parse error"}} version:nil deadline:responseDeadline];
        return;
    }
    [self.lock lock];
    requestActive = _running && !_stopping && _generation == generation;
    [self.lock unlock];
    if (!requestActive) return;
    BOOL notification = NO;
    NSDictionary<NSString *, id> *response = nil;
    @try {
        response = WQMCPHandleMessage(message, tools, handler, &notification);
    } @catch (__unused NSException *exception) {
        [self sendStatus:client code:500 message:@"Internal Server Error" deadline:WQMCPMonotonicSeconds() + WQMCPResponseTimeout];
        return;
    }
    responseDeadline = WQMCPMonotonicSeconds() + WQMCPResponseTimeout;
    if (notification) {
        [self sendStatus:client code:202 message:@"Accepted" deadline:responseDeadline];
        return;
    }
    NSString *version = nil;
    if ([response[@"result"] isKindOfClass:NSDictionary.class]) {
        id negotiated = response[@"result"][@"protocolVersion"];
        if ([negotiated isKindOfClass:NSString.class] && [WQMCPSupportedProtocolVersions() containsObject:negotiated]) version = negotiated;
    }
    if (!version) version = protocolHeader;
    NSInteger status = [response[@"error"][@"code"] integerValue] == -32600 ? 400 : 200;
    [self sendJSON:client status:status object:response ?: @{} version:version deadline:responseDeadline];
}

- (void)sendJSON:(int)client status:(NSInteger)status object:(NSDictionary<NSString *, id> *)object version:(NSString *)version deadline:(double)deadline
{
    NSError *error = nil;
    NSData *body = nil;
    @try {
        body = [NSJSONSerialization dataWithJSONObject:object options:0 error:&error];
    } @catch (__unused NSException *exception) {
        body = nil;
    }
    if (!body || error || body.length > 8 * 1024 * 1024) {
        [self sendStatus:client code:500 message:@"Internal Server Error" deadline:deadline];
        return;
    }
    NSMutableString *header = [NSMutableString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Type: application/json\r\nContent-Length: %lu\r\nConnection: close\r\nCache-Control: no-store\r\n", (long)status, status == 200 ? @"OK" : @"Bad Request", (unsigned long)body.length];
    if ([WQMCPSupportedProtocolVersions() containsObject:version]) [header appendFormat:@"MCP-Protocol-Version: %@\r\n", version];
    [header appendString:@"\r\n"];
    NSMutableData *response = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [response appendData:body];
    [self sendData:response to:client deadline:deadline];
}

- (void)sendStatus:(int)client code:(NSInteger)code message:(NSString *)message deadline:(double)deadline
{
    [self sendStatus:client code:code message:message allowPost:NO deadline:deadline];
}

- (void)sendStatus:(int)client code:(NSInteger)code message:(NSString *)message allowPost:(BOOL)allowPost deadline:(double)deadline
{
    NSString *allow = allowPost ? @"Allow: POST\r\n" : @"";
    NSString *authenticate = code == 401 ? @"WWW-Authenticate: Bearer realm=\"WQFiles MCP\"\r\n" : @"";
    NSData *response = [[NSString stringWithFormat:@"HTTP/1.1 %ld %@\r\n%@%@Content-Length: 0\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n", (long)code, message, allow, authenticate] dataUsingEncoding:NSUTF8StringEncoding];
    [self sendData:response to:client deadline:deadline];
}

- (void)sendData:(NSData *)data to:(int)client deadline:(double)deadline
{
    const uint8_t *bytes = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining && WQMCPWaitForSocket(client, POLLOUT, deadline)) {
        ssize_t amount = send(client, bytes, remaining, MSG_DONTWAIT);
        if (amount < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (amount <= 0) return;
        bytes += amount;
        remaining -= (NSUInteger)amount;
    }
}

- (void)enteredBackground
{
#if TARGET_OS_IOS
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf enteredBackground]; });
        return;
    }
    if (!self.running || self.backgroundTask != UIBackgroundTaskInvalid) return;
    __weak typeof(self) weakSelf = self;
    self.backgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQFiles MCP request" expirationHandler:^{
        WQMCPServer *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf stop];
    }];
#endif
}

- (void)enteredForeground
{
#if TARGET_OS_IOS
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf enteredForeground]; });
        return;
    }
    UIBackgroundTaskIdentifier task = self.backgroundTask;
    self.backgroundTask = UIBackgroundTaskInvalid;
    if (task != UIBackgroundTaskInvalid) [UIApplication.sharedApplication endBackgroundTask:task];
#endif
}

- (void)stop
{
    [self.lock lock];
    if (_stopping || !_running) {
        [self.lock unlock];
        return;
    }
    _stopping = YES;
    _running = NO;
    _generation++;
    NSArray<WQMCPListener *> *listeners = [_listeners copy];
    [_listeners removeAllObjects];
    for (NSNumber *client in _clients) shutdown(client.intValue, SHUT_RDWR);
    _loopbackURL = nil;
    _lanURL = nil;
    [self.lock unlock];
    for (WQMCPListener *listener in listeners) dispatch_source_cancel(listener.source);
    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(self.listenerGroup, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMCPServer *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.lock lock];
        strongSelf.stopping = NO;
        [strongSelf.lock unlock];
    });
    [self enteredForeground];
}

- (void)dealloc
{
    _running = NO;
    for (NSNumber *client in _clients) shutdown(client.intValue, SHUT_RDWR);
    for (WQMCPListener *listener in _listeners) {
        if (listener.source) dispatch_source_cancel(listener.source);
        else close(listener.descriptor);
    }
#if TARGET_OS_IOS
    UIBackgroundTaskIdentifier task = _backgroundTask;
    if (task != UIBackgroundTaskInvalid) {
        dispatch_async(dispatch_get_main_queue(), ^{ [UIApplication.sharedApplication endBackgroundTask:task]; });
    }
#endif
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

@end

WQMCPServer *WQMCPSharedServer(void)
{
    static WQMCPServer *server;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ server = [WQMCPServer new]; });
    return server;
}
