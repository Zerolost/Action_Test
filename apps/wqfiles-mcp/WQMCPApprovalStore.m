#import "WQMCPApprovalStore.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <sys/stat.h>
#import <unistd.h>

NSUInteger const WQMCPMaximumPendingRequests = 32;
NSUInteger const WQMCPMaximumStoredRequests = 128;
static NSUInteger const WQMCPMaximumManifestItems = 50000;
static NSUInteger const WQMCPRecordBytes = 16 * 1024 * 1024;
static NSUInteger const WQMCPStoreBytes = 64 * 1024 * 1024;
static NSTimeInterval const WQMCPLifetime = 900;
static NSTimeInterval const WQMCPHistoryLifetime = 7 * 86400;

static BOOL WQMCPIdentifier(id value)
{
    return [value isKindOfClass:NSString.class] && [value length] == 36 && [[NSUUID alloc] initWithUUIDString:value] != nil;
}

static BOOL WQMCPJSON(id value, NSUInteger depth, NSUInteger *nodes)
{
    if (depth > 32 || ++*nodes > 400000) return NO;
    if ([value isKindOfClass:NSString.class]) return [value length] <= 2 * 1024 * 1024;
    if ([value isKindOfClass:NSNumber.class]) return isfinite([value doubleValue]);
    if (value == NSNull.null) return YES;
    if ([value isKindOfClass:NSArray.class]) {
        for (id item in value) if (!WQMCPJSON(item, depth + 1, nodes)) return NO;
        return YES;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        for (id key in value) {
            if (![key isKindOfClass:NSString.class] || [key length] > 4096 || !WQMCPJSON(value[key], depth + 1, nodes)) return NO;
        }
        return YES;
    }
    return NO;
}

static NSData *WQMCPEncode(id value, NSUInteger limit)
{
    if (![value isKindOfClass:NSDictionary.class] && ![value isKindOfClass:NSArray.class]) return nil;
    NSUInteger nodes = 0;
    if (!WQMCPJSON(value, 0, &nodes)) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    return data.length && data.length <= limit ? data : nil;
}

static NSDictionary *WQMCPSnapshot(NSData *data)
{
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSData *WQMCPDigest(NSData *data)
{
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:sizeof digest];
}

static BOOL WQMCPTime(id value)
{
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() && isfinite([value doubleValue]);
}

static BOOL WQMCPActive(NSDictionary *record)
{
    return [@[@"pending", @"approved", @"running", @"executing"] containsObject:record[@"status"]];
}

@interface WQMCPApprovalStore ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *records;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSData *> *digests;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *sizes;
@property (nonatomic, strong) NSRecursiveLock *lock;
@property (nonatomic, copy) NSString *directory;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
@property (nonatomic) int directoryFD;
@property (nonatomic) BOOL available;
@end

@implementation WQMCPApprovalStore

+ (instancetype)sharedStore
{
    static WQMCPApprovalStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [WQMCPApprovalStore new]; });
    return store;
}

- (instancetype)init
{
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [self initWithDirectory:[base stringByAppendingPathComponent:@"MCPRequests"]];
}

- (instancetype)initWithDirectory:(NSString *)directory
{
    return [self initWithDirectory:directory clock:^NSTimeInterval { return NSDate.date.timeIntervalSince1970; }];
}

- (instancetype)initWithDirectory:(NSString *)directory clock:(NSTimeInterval (^)(void))clock
{
    if ((self = [super init])) {
        _directoryFD = -1;
        _lock = [NSRecursiveLock new];
        _records = [NSMutableDictionary new];
        _digests = [NSMutableDictionary new];
        _sizes = [NSMutableDictionary new];
        _clock = [clock copy];
        if (![directory isKindOfClass:NSString.class] || !directory.isAbsolutePath || !clock) return self;
        NSString *parent = directory.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath;
        _directory = [parent stringByAppendingPathComponent:directory.lastPathComponent];
        [NSFileManager.defaultManager createDirectoryAtPath:_directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
        struct stat directoryStat = {0};
        if (lstat(_directory.fileSystemRepresentation, &directoryStat) == 0 && S_ISDIR(directoryStat.st_mode) && directoryStat.st_uid == geteuid())
            chmod(_directory.fileSystemRepresentation, 0700);
        _directoryFD = open(_directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        _available = [self directoryIsSafe];
        if (_available) [self loadRecords];
    }
    return self;
}

- (void)dealloc
{
    if (_directoryFD >= 0) close(_directoryFD);
}

- (BOOL)directoryIsSafe
{
    struct stat held = {0}, named = {0};
    return self.directoryFD >= 0 && fstat(self.directoryFD, &held) == 0 && lstat(self.directory.fileSystemRepresentation, &named) == 0 &&
        S_ISDIR(held.st_mode) && S_ISDIR(named.st_mode) && held.st_dev == named.st_dev && held.st_ino == named.st_ino &&
        held.st_uid == geteuid() && (held.st_mode & 07777) == 0700;
}

- (NSData *)readData:(NSString *)requestID
{
    if (!WQMCPIdentifier(requestID) || ![self directoryIsSafe]) return nil;
    NSString *name = [requestID stringByAppendingPathExtension:@"json"];
    int fd = openat(self.directoryFD, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st = {0};
    BOOL safe = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == geteuid() &&
        (st.st_mode & 07777) == 0600 && st.st_nlink == 1 && st.st_size > 0 && (unsigned long long)st.st_size <= WQMCPRecordBytes;
    NSMutableData *data = safe ? [NSMutableData dataWithLength:(NSUInteger)st.st_size] : nil;
    NSUInteger offset = 0;
    while (data && offset < data.length) {
        ssize_t count = read(fd, (uint8_t *)data.mutableBytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { data = nil; break; }
        offset += (NSUInteger)count;
    }
    uint8_t extra;
    if (data && read(fd, &extra, 1) != 0) data = nil;
    close(fd);
    return data;
}

- (BOOL)writeRecord:(NSDictionary *)record digest:(NSData **)digest size:(NSUInteger *)size
{
    NSString *requestID = record[@"id"];
    if (!WQMCPIdentifier(requestID) || ![self directoryIsSafe]) return NO;
    NSData *data = WQMCPEncode(record, WQMCPRecordBytes);
    if (!data) return NO;
    NSString *name = [requestID stringByAppendingPathExtension:@"json"];
    struct stat old = {0};
    int existing = fstatat(self.directoryFD, name.fileSystemRepresentation, &old, AT_SYMLINK_NOFOLLOW);
    if (existing == 0 && (!S_ISREG(old.st_mode) || old.st_uid != geteuid() || old.st_nlink != 1)) return NO;
    if (existing != 0 && errno != ENOENT) return NO;
    NSString *temporary = [[NSUUID.UUID.UUIDString stringByAppendingString:@".tmp"] copy];
    int fd = openat(self.directoryFD, temporary.fileSystemRepresentation,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0;
    BOOL ok = YES;
    while (offset < data.length) {
        ssize_t count = write(fd, bytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { ok = NO; break; }
        offset += (NSUInteger)count;
    }
    if (ok && (fchmod(fd, 0600) != 0 || fsync(fd) != 0)) ok = NO;
    if (close(fd) != 0) ok = NO;
    if (ok && renameat(self.directoryFD, temporary.fileSystemRepresentation, self.directoryFD, name.fileSystemRepresentation) != 0) ok = NO;
    if (ok && fsync(self.directoryFD) != 0) ok = NO;
    if (!ok) unlinkat(self.directoryFD, temporary.fileSystemRepresentation, 0);
    if (!ok) return NO;
    struct stat saved = {0};
    if (fstatat(self.directoryFD, name.fileSystemRepresentation, &saved, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISREG(saved.st_mode) || saved.st_uid != geteuid() || saved.st_nlink != 1 || saved.st_size != (off_t)data.length ||
        (saved.st_mode & 07777) != 0600) return NO;
    NSData *verified = [self readData:requestID];
    if (![verified isEqualToData:data]) return NO;
    if (digest) *digest = WQMCPDigest(data);
    if (size) *size = data.length;
    return YES;
}

- (void)removeRecord:(NSString *)requestID
{
    if (!WQMCPIdentifier(requestID)) return;
    NSString *name = [requestID stringByAppendingPathExtension:@"json"];
    unlinkat(self.directoryFD, name.fileSystemRepresentation, 0);
    [self.records removeObjectForKey:requestID];
    [self.digests removeObjectForKey:requestID];
    [self.sizes removeObjectForKey:requestID];
}

- (NSDictionary *)validatedRecord:(id)raw filenameID:(NSString *)filenameID
{
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *record = raw;
    NSSet *statuses = [NSSet setWithArray:@[@"pending", @"approved", @"running", @"executing", @"completed", @"failed", @"denied", @"cancelled", @"expired", @"interrupted"]];
    NSSet *keys = [NSSet setWithArray:@[@"id", @"operation", @"arguments", @"manifest", @"summary", @"status", @"createdAt", @"updatedAt", @"expiresAt", @"result"]];
    for (id key in record) if (![keys containsObject:key]) return nil;
    if (!WQMCPTime(record[@"createdAt"]) || !WQMCPTime(record[@"updatedAt"]) || !WQMCPTime(record[@"expiresAt"])) return nil;
    NSTimeInterval created = [record[@"createdAt"] doubleValue];
    NSTimeInterval expires = [record[@"expiresAt"] doubleValue];
    if (!WQMCPIdentifier(record[@"id"]) || ![record[@"id"] isEqualToString:filenameID] ||
        ![record[@"operation"] isKindOfClass:NSString.class] || ![record[@"operation"] length] || [record[@"operation"] length] > 128 ||
        ![record[@"arguments"] isKindOfClass:NSDictionary.class] || ![record[@"manifest"] isKindOfClass:NSArray.class] ||
        [record[@"manifest"] count] > WQMCPMaximumManifestItems || ![record[@"summary"] isKindOfClass:NSDictionary.class] ||
        ![record[@"status"] isKindOfClass:NSString.class] || ![statuses containsObject:record[@"status"]] || expires < created || expires > created + WQMCPLifetime + 60 ||
        [record[@"updatedAt"] doubleValue] < created || !WQMCPEncode(record, WQMCPRecordBytes)) return nil;
    for (id item in record[@"manifest"]) if (![item isKindOfClass:NSDictionary.class]) return nil;
    if (record[@"result"] && ![record[@"result"] isKindOfClass:NSDictionary.class]) return nil;
    return WQMCPSnapshot(WQMCPEncode(record, WQMCPRecordBytes));
}

- (void)loadRecords
{
    if (!self.available) return;
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.directory error:nil];
    NSMutableArray<NSDictionary *> *loaded = [NSMutableArray new];
    NSTimeInterval now = self.clock();
    for (NSString *name in names) {
        if (![name.pathExtension isEqualToString:@"json"]) continue;
        NSString *requestID = name.stringByDeletingPathExtension;
        if (!WQMCPIdentifier(requestID)) continue;
        int fd = openat(self.directoryFD, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        struct stat st = {0};
        BOOL validFile = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == geteuid() && st.st_nlink == 1 &&
            st.st_size > 0 && (unsigned long long)st.st_size <= WQMCPRecordBytes && fchmod(fd, 0600) == 0;
        NSMutableData *data = validFile ? [NSMutableData dataWithLength:(NSUInteger)st.st_size] : nil;
        NSUInteger offset = 0;
        while (data && offset < data.length) {
            ssize_t count = read(fd, (uint8_t *)data.mutableBytes + offset, data.length - offset);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) { data = nil; break; }
            offset += (NSUInteger)count;
        }
        close(fd);
        NSDictionary *record = [self validatedRecord:WQMCPSnapshot(data) filenameID:requestID];
        NSTimeInterval created = [record[@"createdAt"] doubleValue];
        if (!record || created > now + 60 || now - created > WQMCPHistoryLifetime) {
            if (validFile && st.st_uid == geteuid()) unlinkat(self.directoryFD, name.fileSystemRepresentation, 0);
            continue;
        }
        if ([record[@"status"] isEqualToString:@"pending"] && [record[@"expiresAt"] doubleValue] <= now) {
            NSMutableDictionary *expired = [record mutableCopy];
            expired[@"status"] = @"expired";
            expired[@"updatedAt"] = @(now);
            record = WQMCPSnapshot(WQMCPEncode(expired, WQMCPRecordBytes));
        } else if ([@[@"approved", @"running", @"executing"] containsObject:record[@"status"]]) {
            NSMutableDictionary *interrupted = [record mutableCopy];
            interrupted[@"status"] = @"interrupted";
            interrupted[@"updatedAt"] = @(now);
            record = WQMCPSnapshot(WQMCPEncode(interrupted, WQMCPRecordBytes));
        }
        NSData *encoded = WQMCPEncode(record, WQMCPRecordBytes);
        if (!encoded) continue;
        NSData *digest = WQMCPDigest(encoded);
        if (![data isEqualToData:encoded]) {
            if (![self writeRecord:record digest:&digest size:nil]) continue;
        }
        self.records[requestID] = record;
        self.digests[requestID] = digest;
        self.sizes[requestID] = @(encoded.length);
        [loaded addObject:record];
    }
    [loaded sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"createdAt"] compare:b[@"createdAt"]];
    }];
    NSUInteger pending = 0;
    for (NSDictionary *record in loaded) {
        if (![record[@"status"] isEqualToString:@"pending"]) continue;
        if (++pending <= WQMCPMaximumPendingRequests) continue;
        NSMutableDictionary *interrupted = [record mutableCopy];
        interrupted[@"status"] = @"interrupted";
        interrupted[@"updatedAt"] = @(now);
        NSData *digest = nil;
        NSUInteger size = 0;
        if ([self writeRecord:interrupted digest:&digest size:&size]) {
            self.records[record[@"id"]] = WQMCPSnapshot(WQMCPEncode(interrupted, WQMCPRecordBytes));
            self.digests[record[@"id"]] = digest;
            self.sizes[record[@"id"]] = @(size);
        }
    }
    [self enforceCapacity];
}

- (NSArray<NSString *> *)oldestHistoryIDs
{
    NSArray *ids = [self.records.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [self.records[a][@"createdAt"] compare:self.records[b][@"createdAt"]];
    }];
    NSMutableArray *history = [NSMutableArray new];
    for (NSString *identifier in ids) if (!WQMCPActive(self.records[identifier])) [history addObject:identifier];
    return history;
}

- (void)enforceCapacity
{
    while (self.records.count > WQMCPMaximumStoredRequests) {
        NSString *oldest = self.oldestHistoryIDs.firstObject;
        if (!oldest) break;
        [self removeRecord:oldest];
    }
    NSUInteger totalBytes = 0;
    for (NSNumber *size in self.sizes.allValues) {
        if (NSUIntegerMax - totalBytes < size.unsignedIntegerValue) { totalBytes = NSUIntegerMax; break; }
        totalBytes += size.unsignedIntegerValue;
    }
    while (totalBytes > WQMCPStoreBytes) {
        NSString *oldest = self.oldestHistoryIDs.firstObject;
        if (!oldest) break;
        totalBytes -= self.sizes[oldest].unsignedIntegerValue;
        [self removeRecord:oldest];
    }
}

- (NSDictionary *)recordForID:(NSString *)requestID
{
    if (!WQMCPIdentifier(requestID)) return nil;
    NSDictionary *record = self.records[requestID];
    NSData *data = record ? [self readData:requestID] : nil;
    if (!data || ![WQMCPDigest(data) isEqualToData:self.digests[requestID]]) return nil;
    return record;
}

- (void)expireRecord:(NSDictionary *)old
{
    NSMutableDictionary *expired = [old mutableCopy];
    expired[@"status"] = @"expired";
    expired[@"updatedAt"] = @(self.clock());
    NSString *identifier = old[@"id"];
    NSDictionary *snapshot = WQMCPSnapshot(WQMCPEncode(expired, WQMCPRecordBytes));
    if (!snapshot) return;
    NSData *digest = nil;
    NSUInteger size = 0;
    if ([self writeRecord:snapshot digest:&digest size:&size]) {
        self.records[identifier] = snapshot;
        self.digests[identifier] = digest;
        self.sizes[identifier] = @(size);
    } else {
        self.records[identifier] = snapshot;
    }
}

- (NSDictionary *)stageOperation:(NSString *)operation arguments:(NSDictionary *)arguments manifest:(NSArray<NSDictionary<NSString *,id> *> *)manifest summary:(NSDictionary<NSString *,id> *)summary error:(NSString **)errorText
{
    NSData *argsData = WQMCPEncode(arguments, WQMCPRecordBytes);
    NSData *manifestData = WQMCPEncode(manifest, WQMCPRecordBytes);
    NSData *summaryData = WQMCPEncode(summary, WQMCPRecordBytes);
    if (![operation isKindOfClass:NSString.class] || !operation.length || operation.length > 128 ||
        !argsData || ![NSJSONSerialization JSONObjectWithData:argsData options:0 error:nil] ||
        !manifestData || !summaryData || manifest.count > WQMCPMaximumManifestItems) {
        if (errorText) *errorText = @"The request could not be staged safely. Narrow it and request a complete preview again.";
        return nil;
    }
    NSDictionary *frozenArguments = WQMCPSnapshot(argsData);
    NSArray *frozenManifest = [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil];
    NSDictionary *frozenSummary = WQMCPSnapshot(summaryData);
    if (![frozenArguments isKindOfClass:NSDictionary.class] || ![frozenManifest isKindOfClass:NSArray.class] || !frozenSummary) {
        if (errorText) *errorText = @"The request data is not valid JSON.";
        return nil;
    }
    NSTimeInterval now = self.clock();
    [self.lock lock];
    if (!self.available || ![self directoryIsSafe]) {
        [self.lock unlock];
        if (errorText) *errorText = @"The private approval queue is unavailable or its permissions changed.";
        return nil;
    }
    for (NSDictionary *record in [self.records.allValues copy]) {
        if (WQMCPActive(record) && [@[@"pending", @"approved"] containsObject:record[@"status"]] && [record[@"expiresAt"] doubleValue] <= now)
            [self expireRecord:record];
        if (now - [record[@"createdAt"] doubleValue] > WQMCPHistoryLifetime) [self removeRecord:record[@"id"]];
    }
    NSUInteger pending = 0;
    for (NSDictionary *record in self.records.allValues) if ([record[@"status"] isEqualToString:@"pending"]) pending++;
    if (pending >= WQMCPMaximumPendingRequests) {
        [self.lock unlock];
        if (errorText) *errorText = @"The approval queue is full. Review or cancel pending requests in WQFiles first.";
        return nil;
    }
    NSDictionary *record = @{ @"id": NSUUID.UUID.UUIDString, @"operation": operation, @"arguments": frozenArguments,
        @"manifest": frozenManifest, @"summary": frozenSummary, @"status": @"pending", @"createdAt": @(now),
        @"updatedAt": @(now), @"expiresAt": @(now + WQMCPLifetime) };
    NSData *encoded = WQMCPEncode(record, WQMCPRecordBytes);
    if (!encoded) {
        [self.lock unlock];
        if (errorText) *errorText = @"The complete approval record is too large. Narrow the request.";
        return nil;
    }
    while (self.records.count >= WQMCPMaximumStoredRequests) {
        if (self.records.count < WQMCPMaximumStoredRequests) break;
        NSString *oldest = self.oldestHistoryIDs.firstObject;
        if (!oldest) {
            [self.lock unlock];
            if (errorText) *errorText = @"Approval history is full; no completed history can be safely retired.";
            return nil;
        }
        [self removeRecord:oldest];
    }
    NSUInteger total = encoded.length;
    for (NSNumber *size in self.sizes.allValues) {
        if (NSUIntegerMax - total < size.unsignedIntegerValue) { total = NSUIntegerMax; break; }
        total += size.unsignedIntegerValue;
    }
    while (total > WQMCPStoreBytes) {
        NSString *oldest = self.oldestHistoryIDs.firstObject;
        if (!oldest) {
            [self.lock unlock];
            if (errorText) *errorText = @"Approval history is full; no completed history can be safely retired.";
            return nil;
        }
        total -= self.sizes[oldest].unsignedIntegerValue;
        [self removeRecord:oldest];
    }
    NSData *digest = nil;
    NSUInteger size = 0;
    if (![self writeRecord:record digest:&digest size:&size]) {
        [self.lock unlock];
        if (errorText) *errorText = @"The approval request could not be saved with private file permissions.";
        return nil;
    }
    NSDictionary *snapshot = WQMCPSnapshot(WQMCPEncode(record, WQMCPRecordBytes));
    self.records[record[@"id"]] = snapshot;
    self.digests[record[@"id"]] = digest;
    self.sizes[record[@"id"]] = @(size);
    [self.lock unlock];
    return snapshot;
}

- (NSArray<NSDictionary<NSString *,id> *> *)pendingRequests
{
    [self.lock lock];
    NSTimeInterval now = self.clock();
    for (NSDictionary *record in [self.records.allValues copy])
        if ([record[@"status"] isEqualToString:@"pending"] && [record[@"expiresAt"] doubleValue] <= now) [self expireRecord:record];
    NSArray *pending = [self.records.allValues filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *record, NSDictionary *bindings) {
        (void)bindings;
        return [record[@"status"] isEqualToString:@"pending"] && [self recordForID:record[@"id"]] != nil;
    }]];
    NSArray *sorted = [pending sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"createdAt"] compare:b[@"createdAt"]];
    }];
    NSMutableArray *copies = [NSMutableArray new];
    for (NSDictionary *record in sorted) [copies addObject:WQMCPSnapshot(WQMCPEncode(record, WQMCPRecordBytes))];
    [self.lock unlock];
    return copies;
}

- (NSDictionary *)requestWithID:(NSString *)requestID
{
    [self.lock lock];
    NSDictionary *record = [self recordForID:requestID];
    NSTimeInterval now = self.clock();
    if (record && [@[@"pending", @"approved"] containsObject:record[@"status"]] && [record[@"expiresAt"] doubleValue] <= now) {
        [self expireRecord:record];
        record = [self recordForID:requestID];
    }
    NSDictionary *copy = record ? WQMCPSnapshot(WQMCPEncode(record, WQMCPRecordBytes)) : nil;
    [self.lock unlock];
    return copy;
}

- (NSArray<NSDictionary<NSString *,id> *> *)manifestForRequest:(NSString *)requestID offset:(NSUInteger)offset limit:(NSUInteger)limit
{
    NSDictionary *record = [self requestWithID:requestID];
    NSArray *manifest = [record[@"manifest"] isKindOfClass:NSArray.class] ? record[@"manifest"] : @[];
    if (offset >= manifest.count || !limit) return @[];
    NSUInteger start = MIN(offset, manifest.count);
    NSUInteger count = MIN(limit, manifest.count - start);
    NSArray *page = [manifest subarrayWithRange:NSMakeRange(start, count)];
    return [NSJSONSerialization JSONObjectWithData:WQMCPEncode(page, WQMCPRecordBytes) options:0 error:nil] ?: @[];
}

- (BOOL)transitionRequest:(NSString *)requestID from:(NSString *)expected to:(NSString *)next error:(NSString **)errorText
{
    [self.lock lock];
    NSDictionary *old = [self recordForID:requestID];
    NSTimeInterval now = self.clock();
    if (!old || ![old[@"status"] isEqualToString:expected]) {
        [self.lock unlock];
        if (errorText) *errorText = @"This request is no longer available in its current state.";
        return NO;
    }
    if ([old[@"status"] isEqualToString:@"pending"] || [old[@"status"] isEqualToString:@"approved"]) {
        if ([old[@"expiresAt"] doubleValue] <= now) {
            [self expireRecord:old];
            [self.lock unlock];
            if (errorText) *errorText = @"The preview expired. Request a fresh preview.";
            return NO;
        }
    }
    NSMutableDictionary *updated = [old mutableCopy];
    updated[@"status"] = next;
    updated[@"updatedAt"] = @(now);
    NSData *digest = nil;
    NSUInteger size = 0;
    if (![self writeRecord:updated digest:&digest size:&size]) {
        [self.lock unlock];
        if (errorText) *errorText = @"The approval state could not be saved.";
        return NO;
    }
    self.records[requestID] = WQMCPSnapshot(WQMCPEncode(updated, WQMCPRecordBytes));
    self.digests[requestID] = digest;
    self.sizes[requestID] = @(size);
    [self.lock unlock];
    return YES;
}

- (BOOL)approveRequest:(NSString *)requestID error:(NSString **)errorText
{
    return [self transitionRequest:requestID from:@"pending" to:@"approved" error:errorText];
}

- (BOOL)rejectRequest:(NSString *)requestID
{
    return [self transitionRequest:requestID from:@"pending" to:@"denied" error:nil];
}

- (BOOL)cancelRequest:(NSString *)requestID error:(NSString **)errorText
{
    return [self transitionRequest:requestID from:@"pending" to:@"cancelled" error:errorText];
}

- (NSDictionary *)claimApprovedRequest:(NSString *)requestID
{
    if (![self transitionRequest:requestID from:@"approved" to:@"running" error:nil]) return nil;
    return [self requestWithID:requestID];
}

- (void)finishRequest:(NSString *)requestID result:(NSDictionary<NSString *,id> *)result success:(BOOL)success
{
    NSData *resultData = WQMCPEncode([result isKindOfClass:NSDictionary.class] ? result : @{}, 1024 * 1024);
    NSDictionary *resultCopy = resultData ? WQMCPSnapshot(resultData) : @{@"error": @"Result exceeded the safe storage limit."};
    [self.lock lock];
    NSDictionary *old = [self recordForID:requestID];
    if (old && [old[@"status"] isEqualToString:@"running"]) {
        NSMutableDictionary *updated = [old mutableCopy];
        updated[@"status"] = success ? @"completed" : @"failed";
        updated[@"result"] = resultCopy;
        updated[@"updatedAt"] = @(self.clock());
        NSData *digest = nil;
        NSUInteger size = 0;
        if ([self writeRecord:updated digest:&digest size:&size]) {
            self.records[requestID] = WQMCPSnapshot(WQMCPEncode(updated, WQMCPRecordBytes));
            self.digests[requestID] = digest;
            self.sizes[requestID] = @(size);
        }
    }
    [self.lock unlock];
}

@end
