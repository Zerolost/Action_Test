#import "WQMCPProtocol.h"
#import <math.h>
#import <limits.h>

static const NSUInteger WQMCPHTTPHeaderLimit = 16384;
static const unsigned long long WQMCPHTTPBodyLimit = 2 * 1024 * 1024;

@interface WQMCPHTTPRequestHeaders ()
@property (nonatomic, readwrite, copy) NSString *method;
@property (nonatomic, readwrite, copy) NSString *target;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, readwrite) NSUInteger bodyOffset;
@property (nonatomic, readwrite) unsigned long long bodyLength;
@end

@implementation WQMCPHTTPRequestHeaders
@end

static BOOL WQMCPHTTPIsTokenCharacter(unichar character)
{
    if ((character >= '0' && character <= '9') || (character >= 'A' && character <= 'Z') ||
        (character >= 'a' && character <= 'z')) return YES;
    switch (character) {
        case '!': case '#': case '$': case '%': case '&': case '\'': case '*': case '+': case '-':
        case '.': case '^': case '_': case '`': case '|': case '~':
            return YES;
        default:
            return NO;
    }
}

static BOOL WQMCPHTTPIsHeaderValueValid(NSString *value)
{
    for (NSUInteger index = 0; index < value.length; index++) {
        unichar character = [value characterAtIndex:index];
        if ((character < 32 && character != '\t') || character > 126) return NO;
    }
    return YES;
}

static NSString *WQMCPHTTPTrimOWS(NSString *value)
{
    NSUInteger start = 0;
    NSUInteger end = value.length;
    while (start < end && ([value characterAtIndex:start] == ' ' || [value characterAtIndex:start] == '\t')) start++;
    while (end > start && ([value characterAtIndex:end - 1] == ' ' || [value characterAtIndex:end - 1] == '\t')) end--;
    return [value substringWithRange:NSMakeRange(start, end - start)];
}

static BOOL WQMCPHTTPParseContentLength(NSString *value, unsigned long long *length)
{
    if (!value.length) return NO;
    unsigned long long parsed = 0;
    for (NSUInteger index = 0; index < value.length; index++) {
        unichar character = [value characterAtIndex:index];
        if (character < '0' || character > '9') return NO;
        unsigned int digit = (unsigned int)(character - '0');
        if (parsed > (ULLONG_MAX - digit) / 10) return NO;
        parsed = parsed * 10 + digit;
    }
    if (parsed > WQMCPHTTPBodyLimit) return NO;
    if (length) *length = parsed;
    return YES;
}

WQMCPHTTPRequestHeaders * _Nullable WQMCPParseHTTPRequestHeaders(NSData *data, NSInteger *httpStatusCode)
{
    if (httpStatusCode) *httpStatusCode = 400;
    if (!data) return nil;
    NSData *delimiter = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange separator = [data rangeOfData:delimiter options:0 range:NSMakeRange(0, data.length)];
    if (separator.location == NSNotFound) {
        if (data.length >= WQMCPHTTPHeaderLimit && httpStatusCode) *httpStatusCode = 431;
        return nil;
    }
    NSUInteger bodyOffset = NSMaxRange(separator);
    if (bodyOffset > WQMCPHTTPHeaderLimit) {
        if (httpStatusCode) *httpStatusCode = 431;
        return nil;
    }
    NSData *headerData = [data subdataWithRange:NSMakeRange(0, separator.location)];
    NSString *headerText = [[NSString alloc] initWithData:headerData encoding:NSASCIIStringEncoding];
    if (!headerText) return nil;
    NSArray<NSString *> *lines = [headerText componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *requestParts = lines.count ? [lines[0] componentsSeparatedByString:@" "] : @[];
    if (requestParts.count != 3 || !requestParts[0].length || !requestParts[1].length ||
        ![requestParts[2] isEqualToString:@"HTTP/1.1"]) return nil;
    for (NSUInteger index = 0; index < requestParts[0].length; index++) {
        if (!WQMCPHTTPIsTokenCharacter([requestParts[0] characterAtIndex:index])) return nil;
    }
    for (NSUInteger index = 0; index < requestParts[1].length; index++) {
        unichar character = [requestParts[1] characterAtIndex:index];
        if (character <= 32 || character >= 127) return nil;
    }
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary new];
    for (NSUInteger index = 1; index < lines.count; index++) {
        NSString *line = lines[index];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) return nil;
        NSString *name = [line substringToIndex:colon.location];
        for (NSUInteger characterIndex = 0; characterIndex < name.length; characterIndex++) {
            if (!WQMCPHTTPIsTokenCharacter([name characterAtIndex:characterIndex])) return nil;
        }
        NSString *key = name.lowercaseString;
        if (headers[key]) return nil;
        NSString *value = WQMCPHTTPTrimOWS([line substringFromIndex:colon.location + 1]);
        if (!WQMCPHTTPIsHeaderValueValid(value)) return nil;
        headers[key] = value;
    }
    if (headers[@"transfer-encoding"]) return nil;
    if (headers[@"expect"]) {
        if (httpStatusCode) *httpStatusCode = 417;
        return nil;
    }
    unsigned long long bodyLength = 0;
    NSString *lengthValue = headers[@"content-length"];
    if (lengthValue && !WQMCPHTTPParseContentLength(lengthValue, &bodyLength)) {
        BOOL digitsOnly = lengthValue.length > 0;
        for (NSUInteger index = 0; index < lengthValue.length; index++) {
            unichar character = [lengthValue characterAtIndex:index];
            if (character < '0' || character > '9') digitsOnly = NO;
        }
        if (digitsOnly && httpStatusCode) *httpStatusCode = 413;
        return nil;
    }
    WQMCPHTTPRequestHeaders *request = [WQMCPHTTPRequestHeaders new];
    request.method = requestParts[0];
    request.target = requestParts[1];
    request.headers = [headers copy];
    request.bodyOffset = bodyOffset;
    request.bodyLength = bodyLength;
    if (httpStatusCode) *httpStatusCode = 0;
    return request;
}

BOOL WQMCPHTTPHostMatchesListener(NSString *host, NSString *listenerAddress, uint16_t port, BOOL *loopback)
{
    if (loopback) *loopback = NO;
    if (!host.length || !listenerAddress.length || port == 0) return NO;
    BOOL isLoopback = [listenerAddress isEqualToString:@"127.0.0.1"];
    NSString *expected = [NSString stringWithFormat:@"%@:%u", listenerAddress, port];
    if ([host caseInsensitiveCompare:expected] == NSOrderedSame) {
        if (loopback) *loopback = isLoopback;
        return YES;
    }
    NSString *localhost = [NSString stringWithFormat:@"localhost:%u", port];
    if (isLoopback && [host caseInsensitiveCompare:localhost] == NSOrderedSame) {
        if (loopback) *loopback = YES;
        return YES;
    }
    return NO;
}

BOOL WQMCPHTTPOriginMatchesHost(NSString *origin, NSString *host, BOOL loopback, uint16_t port)
{
    NSString *expected = [@"http://" stringByAppendingString:host];
    BOOL localAuthority = [host caseInsensitiveCompare:[NSString stringWithFormat:@"127.0.0.1:%u", port]] == NSOrderedSame ||
        [host caseInsensitiveCompare:[NSString stringWithFormat:@"localhost:%u", port]] == NSOrderedSame;
    if (loopback && !localAuthority) return NO;
    return origin.length > 0 && [origin caseInsensitiveCompare:expected] == NSOrderedSame;
}

static BOOL WQMCPConstantTimeEqual(NSData *left, NSData *right)
{
    NSUInteger leftLength = left.length;
    NSUInteger rightLength = right.length;
    NSUInteger length = MAX(leftLength, rightLength);
    const uint8_t *leftBytes = left.bytes;
    const uint8_t *rightBytes = right.bytes;
    NSUInteger difference = leftLength ^ rightLength;
    for (NSUInteger index = 0; index < length; index++) {
        uint8_t leftByte = index < leftLength ? leftBytes[index] : 0;
        uint8_t rightByte = index < rightLength ? rightBytes[index] : 0;
        difference |= (NSUInteger)(leftByte ^ rightByte);
    }
    return difference == 0;
}

BOOL WQMCPHTTPAuthorizationMatchesToken(NSString *authorization, NSString *token)
{
    if (!authorization || !token) return NO;
    NSRange separator = [authorization rangeOfString:@" "];
    if (separator.location == NSNotFound || separator.location == 0 || separator.location + 1 >= authorization.length ||
        [[authorization substringToIndex:separator.location] caseInsensitiveCompare:@"Bearer"] != NSOrderedSame) return NO;
    NSString *provided = [authorization substringFromIndex:separator.location + 1];
    if ([provided rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return NO;
    NSData *providedData = [provided dataUsingEncoding:NSUTF8StringEncoding];
    NSData *tokenData = [token dataUsingEncoding:NSUTF8StringEncoding];
    return WQMCPConstantTimeEqual(providedData, tokenData);
}

NSInteger WQMCPHTTPRouteStatus(NSString *method, NSString *target)
{
    if (![target isEqualToString:@"/mcp"]) return 404;
    return [method isEqualToString:@"POST"] ? 0 : 405;
}

BOOL WQMCPHTTPContentTypeIsJSON(NSString *contentType)
{
    if (!contentType.length) return NO;
    NSString *mediaType = [[contentType componentsSeparatedByString:@";"] firstObject];
    mediaType = [WQMCPHTTPTrimOWS(mediaType) lowercaseString];
    return [mediaType isEqualToString:@"application/json"];
}

BOOL WQMCPHTTPAcceptsJSON(NSString *accept)
{
    if (!accept.length) return NO;
    double selectedQuality = -1;
    NSInteger selectedSpecificity = -1;
    for (NSString *entry in [accept componentsSeparatedByString:@","]) {
        NSArray<NSString *> *parts = [entry componentsSeparatedByString:@";"];
        NSString *mediaType = [[WQMCPHTTPTrimOWS(parts.firstObject) lowercaseString] copy];
        NSInteger specificity = [mediaType isEqualToString:@"application/json"] ? 2 :
            [mediaType isEqualToString:@"application/*"] ? 1 : [mediaType isEqualToString:@"*/*"] ? 0 : -1;
        if (specificity < 0) continue;
        double quality = 1;
        BOOL sawQuality = NO;
        for (NSUInteger index = 1; index < parts.count; index++) {
            NSString *parameter = [WQMCPHTTPTrimOWS(parts[index]) lowercaseString];
            if (![parameter hasPrefix:@"q="]) continue;
            if (sawQuality) {
                quality = 0;
                break;
            }
            sawQuality = YES;
            NSString *valueString = [parameter substringFromIndex:2];
            NSScanner *scanner = [NSScanner scannerWithString:valueString];
            scanner.charactersToBeSkipped = nil;
            double value = 0;
            if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value) || value < 0 || value > 1) quality = 0;
            else quality = value;
        }
        if (specificity > selectedSpecificity) {
            selectedSpecificity = specificity;
            selectedQuality = quality;
        } else if (specificity == selectedSpecificity) {
            selectedQuality = MIN(selectedQuality, quality);
        }
    }
    return selectedSpecificity >= 0 && selectedQuality > 0;
}

static NSArray<NSString *> *WQMCPVersions(void)
{
    static NSArray<NSString *> *versions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        versions = @[@"2025-11-25", @"2025-06-18", @"2025-03-26"];
    });
    return versions;
}

NSString *WQMCPCurrentProtocolVersion(void)
{
    return WQMCPVersions().firstObject;
}

NSArray<NSString *> *WQMCPSupportedProtocolVersions(void)
{
    return WQMCPVersions();
}

static BOOL WQMCPValidRequestID(id value)
{
    if ([value isKindOfClass:NSString.class]) return YES;
    if (![value isKindOfClass:NSNumber.class]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    return isfinite([value doubleValue]);
}

static NSDictionary<NSString *, id> *WQMCPError(id requestID, NSInteger code, NSString *message)
{
    return @{ @"jsonrpc": @"2.0", @"id": requestID ?: NSNull.null,
              @"error": @{ @"code": @(code), @"message": message ?: @"Request failed" } };
}

static NSDictionary<NSString *, id> *WQMCPToolError(NSString *message)
{
    return @{ @"content": @[@{ @"type": @"text", @"text": message ?: @"Request failed" }],
              @"isError": @YES };
}

static NSDictionary<NSString *, id> *WQMCPResponse(id requestID, NSDictionary<NSString *, id> *result)
{
    return @{ @"jsonrpc": @"2.0", @"id": requestID, @"result": result ?: @{} };
}

NSDictionary<NSString *, id> * _Nullable WQMCPHandleMessage(id message,
    NSArray<NSDictionary<NSString *, id> *> *tools, WQMCPToolHandler handler, BOOL *notification)
{
    if (notification) *notification = NO;
    if (![message isKindOfClass:NSDictionary.class])
        return WQMCPError(NSNull.null, -32600, @"Invalid Request");
    NSDictionary<NSString *, id> *request = message;
    id requestID = request[@"id"];
    BOOL hasID = requestID != nil;
    if (hasID && !WQMCPValidRequestID(requestID))
        return WQMCPError(NSNull.null, -32600, @"Invalid Request");
    if (![request[@"jsonrpc"] isEqual:@"2.0"] || ![request[@"method"] isKindOfClass:NSString.class] ||
        ![request[@"method"] length])
        return WQMCPError(hasID ? requestID : NSNull.null, -32600, @"Invalid Request");
    id rawParams = request[@"params"];
    if (rawParams && ![rawParams isKindOfClass:NSDictionary.class])
        return WQMCPError(hasID ? requestID : NSNull.null, -32602, @"Invalid params");
    if (!hasID) {
        if (notification) *notification = YES;
        return nil;
    }
    NSDictionary<NSString *, id> *params = [rawParams isKindOfClass:NSDictionary.class] ? rawParams : @{};
    NSString *method = request[@"method"];
    if ([method isEqualToString:@"initialize"]) {
        id version = params[@"protocolVersion"];
        if (![version isKindOfClass:NSString.class] || ![WQMCPVersions() containsObject:version])
            return WQMCPError(requestID, -32602, @"Unsupported or missing protocol version");
        return WQMCPResponse(requestID, @{ @"protocolVersion": version,
            @"capabilities": @{ @"tools": @{ @"listChanged": @NO } },
            @"serverInfo": @{ @"name": @"WQFiles", @"version": @"0.9.63" } });
    }
    if ([method isEqualToString:@"ping"])
        return WQMCPResponse(requestID, @{});
    if ([method isEqualToString:@"tools/list"])
        return WQMCPResponse(requestID, @{ @"tools": tools ?: @[] });
    if ([method isEqualToString:@"tools/call"]) {
        id name = params[@"name"];
        id arguments = params[@"arguments"];
        if (![name isKindOfClass:NSString.class] || (arguments && ![arguments isKindOfClass:NSDictionary.class]))
            return WQMCPError(requestID, -32602, @"tools/call requires a tool name and object arguments");
        BOOL found = NO;
        for (NSDictionary<NSString *, id> *tool in tools) {
            if ([tool[@"name"] isEqual:name]) {
                found = YES;
                break;
            }
        }
        if (!found) return WQMCPError(requestID, -32602, @"Unknown tool");
        NSError *error = nil;
        NSDictionary<NSString *, id> *result = handler ? handler(name, arguments ?: @{}, &error) : nil;
        if (!result) result = WQMCPToolError(error.localizedDescription ?: @"Tool failed");
        return WQMCPResponse(requestID, result);
    }
    return WQMCPError(requestID, -32601, [NSString stringWithFormat:@"Method not found: %@", method]);
}
