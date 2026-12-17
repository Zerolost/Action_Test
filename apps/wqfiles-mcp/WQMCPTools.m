#import "WQMCPTools.h"
#import "WQMCPChanges.h"
#import "WQAccess.h"
#import "WQCacheSafety.h"
#import "WQLaunchServices.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <math.h>
#import <sys/stat.h>
#import <string.h>
#import <unistd.h>

extern dispatch_queue_t wq_io(void);
extern void WQMCPNotifyPendingApproval(NSString *requestID);

static NSString *const WQMCPReadPermission = @"WQMCPReadAccessEnabled";
static NSString *const WQMCPWritePermission = @"WQMCPWriteAccessEnabled";
static NSUInteger const WQMCPPageMaximum = 500;
static NSUInteger const WQMCPTextMaximum = 1024 * 1024;

BOOL WQMCPReadAccessEnabled(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:WQMCPReadPermission];
}

BOOL WQMCPWriteAccessEnabled(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:WQMCPWritePermission];
}

void WQMCPSetReadAccessEnabled(BOOL enabled)
{
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:WQMCPReadPermission];
}

void WQMCPSetWriteAccessEnabled(BOOL enabled)
{
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:WQMCPWritePermission];
}

static NSDictionary<NSString *, id> *WQMCPObjectSchema(NSDictionary<NSString *, id> *properties, NSArray<NSString *> *required)
{
    return @{@"type": @"object", @"properties": properties, @"required": required, @"additionalProperties": @NO};
}

static NSDictionary<NSString *, id> *WQMCPTool(NSString *name, NSString *description,
    NSDictionary<NSString *, id> *properties, NSArray<NSString *> *required)
{
    return @{@"name": name, @"description": description,
             @"inputSchema": WQMCPObjectSchema(properties ?: @{}, required ?: @[])};
}

NSArray<NSDictionary<NSString *, id> *> *WQMCPToolDefinitions(void)
{
    static NSArray<NSDictionary<NSString *, id> *> *tools;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *path = @{@"type": @"string", @"minLength": @1, @"maxLength": @4096};
        NSDictionary *offset = @{@"type": @"integer", @"minimum": @0, @"maximum": @9007199254740991};
        NSDictionary *limit = @{@"type": @"integer", @"minimum": @1, @"maximum": @(WQMCPPageMaximum)};
        tools = @[
            WQMCPTool(@"list_roots", @"List known app, extension, shared-group, and system roots visible through WQFiles. Requires MCP read access.", @{}, @[]),
            WQMCPTool(@"list_containers", @"List app and extension data containers and App Groups discovered by WQFiles. Requires MCP read access.", @{}, @[]),
            WQMCPTool(@"list_directory", @"List one folder with metadata and pagination. Requires MCP read access.",
                @{@"path": path, @"offset": offset, @"limit": limit}, @[@"path"]),
            WQMCPTool(@"get_item_info", @"Read file identity, type, size, permissions, and timestamps. Requires MCP read access.",
                @{@"path": path}, @[@"path"]),
            WQMCPTool(@"read_file", @"Read a regular file as UTF-8 text or base64, up to 1 MiB per call. Requires MCP read access.",
                @{@"path": path, @"max_bytes": @{@"type": @"integer", @"minimum": @1, @"maximum": @(WQMCPTextMaximum)}}, @[@"path"]),
            WQMCPTool(@"read_file_range", @"Read a byte range from a regular file, up to 1 MiB. Requires MCP read access.",
                @{@"path": path, @"offset": offset, @"length": @{@"type": @"integer", @"minimum": @1, @"maximum": @(WQMCPTextMaximum)}}, @[@"path", @"offset", @"length"]),
            WQMCPTool(@"measure_tree", @"Measure regular-file bytes under a folder with the fast bulk reader and report incomplete access. Requires MCP read access.",
                @{@"path": path}, @[@"path"]),
            WQMCPTool(@"scan_storage", @"Measure every discovered app, extension and App Group container in one pass and return the largest first with pagination. Requires MCP read access.",
                @{@"offset": offset, @"limit": limit}, @[]),
            WQMCPTool(@"search_files", @"Search names recursively beneath a folder with a bounded depth, entry budget, and result count. Requires MCP read access.",
                @{@"path": path, @"query": @{@"type": @"string", @"minLength": @1, @"maxLength": @256}, @"limit": @{@"type": @"integer", @"minimum": @1, @"maximum": @1000}, @"max_depth": @{@"type": @"integer", @"minimum": @1, @"maximum": @128}}, @[@"path", @"query"]),
            WQMCPTool(@"list_cache_targets", @"List a bounded set of other apps' cache targets and report incomplete measurements. Requires MCP read access.", @{}, @[]),
            WQMCPTool(@"stage_change", @"Stage a supported file or app-data operation. This never changes files. Small operations list the complete paginated manifest; large or open-ended operations use a clearly marked scope preview. A person must approve in WQFiles.",
                @{@"operation": @{@"type": @"string", @"enum": @[@"create_file", @"create_folder", @"write_file", @"patch_file", @"copy", @"move", @"rename", @"delete", @"delete_tree", @"chmod", @"clean_app_caches", @"clean_all_caches", @"clear_app_data", @"backup_app", @"backup_group", @"restore_app_backup", @"purge_backup", @"restore_recently_deleted", @"create_archive", @"extract_archive", @"clear_group_data"]},
                  @"path": path, @"source": path, @"destination": path, @"new_name": @{@"type": @"string", @"minLength": @1, @"maxLength": @255},
                  @"bundle_id": @{@"type": @"string", @"minLength": @1, @"maxLength": @255}, @"backup_path": path, @"original_path": path,
                  @"data_base64": @{@"type": @"string", @"maxLength": @1400000}, @"offset": @{@"type": @"integer", @"minimum": @0, @"maximum": @9007199254740991},
                  @"mode": @{@"type": @"integer", @"minimum": @0, @"maximum": @511}}, @[@"operation"]),
            WQMCPTool(@"get_change_preview", @"Read a bounded page of a staged manifest. The operation is not approved by this tool.",
                @{@"id": @{@"type": @"string", @"minLength": @36, @"maxLength": @36}, @"offset": @{@"type": @"integer", @"minimum": @0, @"maximum": @9007199254740991}, @"limit": limit}, @[@"id"]),
            WQMCPTool(@"get_change_status", @"Check a staged operation's state. This tool cannot approve, reject, cancel, or execute it.",
                @{@"id": @{@"type": @"string", @"minLength": @36, @"maxLength": @36}}, @[@"id"])
        ];
    });
    return tools;
}

static BOOL WQMCPFail(NSError **error, NSString *message)
{
    if (error) *error = [NSError errorWithDomain:@"WQFiles.MCP" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: @"Request failed"}];
    return NO;
}

static BOOL WQMCPPropertyMatches(id value, NSDictionary *schema)
{
    NSString *type = schema[@"type"];
    if ([type isEqualToString:@"string"]) {
        if (![value isKindOfClass:NSString.class]) return NO;
        NSUInteger length = [value length];
        if (schema[@"minLength"] && length < [schema[@"minLength"] unsignedIntegerValue]) return NO;
        if (schema[@"maxLength"] && length > [schema[@"maxLength"] unsignedIntegerValue]) return NO;
        if (schema[@"enum"] && ![schema[@"enum"] containsObject:value]) return NO;
        return YES;
    }
    if ([type isEqualToString:@"integer"]) {
        if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
        double number = [value doubleValue];
        if (!isfinite(number) || floor(number) != number) return NO;
        if (schema[@"minimum"] && number < [schema[@"minimum"] doubleValue]) return NO;
        if (schema[@"maximum"] && number > [schema[@"maximum"] doubleValue]) return NO;
        return YES;
    }
    if ([type isEqualToString:@"boolean"]) return CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
    return NO;
}

static BOOL WQMCPValidateToolArguments(NSString *name, NSDictionary *arguments, NSError **error)
{
    if (![name isKindOfClass:NSString.class] || ![arguments isKindOfClass:NSDictionary.class])
        return WQMCPFail(error, @"Tool arguments must be an object.");
    NSDictionary *definition = nil;
    for (NSDictionary *candidate in WQMCPToolDefinitions())
        if ([candidate[@"name"] isEqual:name]) { definition = candidate; break; }
    if (!definition) return WQMCPFail(error, @"Unknown MCP tool.");
    NSDictionary *schema = definition[@"inputSchema"];
    NSDictionary *properties = schema[@"properties"];
    NSSet *allowed = [NSSet setWithArray:properties.allKeys];
    for (id key in arguments) {
        if (![key isKindOfClass:NSString.class] || ![allowed containsObject:key])
            return WQMCPFail(error, @"The request contains an unsupported argument.");
        if (!WQMCPPropertyMatches(arguments[key], properties[key]))
            return WQMCPFail(error, [NSString stringWithFormat:@"Invalid type or value for %@.", key]);
    }
    for (NSString *key in schema[@"required"])
        if (!arguments[key]) return WQMCPFail(error, [NSString stringWithFormat:@"Missing required argument: %@.", key]);
    if ([name isEqualToString:@"stage_change"]) {
        NSString *operation = arguments[@"operation"];
        NSDictionary<NSString *, NSArray<NSString *> *> *allowedByOperation = @{
            @"create_file": @[@"operation", @"path", @"data_base64"],
            @"create_folder": @[@"operation", @"path"],
            @"write_file": @[@"operation", @"path", @"data_base64"],
            @"patch_file": @[@"operation", @"path", @"data_base64", @"offset"],
            @"copy": @[@"operation", @"source", @"destination"],
            @"move": @[@"operation", @"source", @"destination"],
            @"rename": @[@"operation", @"path", @"new_name", @"destination"],
            @"delete": @[@"operation", @"path"],
            @"delete_tree": @[@"operation", @"path"],
            @"chmod": @[@"operation", @"path", @"mode"],
            @"clean_app_caches": @[@"operation", @"bundle_id"],
            @"clean_all_caches": @[@"operation"],
            @"clear_app_data": @[@"operation", @"bundle_id"],
            @"clear_group_data": @[@"operation", @"bundle_id"],
            @"backup_app": @[@"operation", @"bundle_id"],
            @"backup_group": @[@"operation", @"bundle_id"],
            @"restore_app_backup": @[@"operation", @"backup_path"],
            @"purge_backup": @[@"operation", @"path"],
            @"restore_recently_deleted": @[@"operation", @"backup_path", @"original_path"],
            @"create_archive": @[@"operation", @"path", @"source", @"destination"],
            @"extract_archive": @[@"operation", @"path", @"destination"]
        };
        NSSet *operationKeys = [NSSet setWithArray:allowedByOperation[operation] ?: @[]];
        for (NSString *key in arguments) if (![operationKeys containsObject:key])
            return WQMCPFail(error, @"The argument does not apply to this operation.");
        NSDictionary<NSString *, NSArray<NSString *> *> *requiredByOperation = @{
            @"create_file": @[@"path", @"data_base64"], @"create_folder": @[@"path"],
            @"write_file": @[@"path", @"data_base64"], @"patch_file": @[@"path", @"data_base64", @"offset"],
            @"copy": @[@"source", @"destination"], @"move": @[@"source", @"destination"],
            @"rename": @[@"path"], @"delete": @[@"path"], @"delete_tree": @[@"path"],
            @"chmod": @[@"path", @"mode"], @"clean_app_caches": @[@"bundle_id"],
            @"clear_app_data": @[@"bundle_id"], @"clear_group_data": @[@"bundle_id"], @"backup_app": @[@"bundle_id"],
            @"backup_group": @[@"bundle_id"], @"restore_app_backup": @[@"backup_path"],
            @"purge_backup": @[@"path"], @"restore_recently_deleted": @[@"backup_path", @"original_path"],
            @"create_archive": @[@"destination"], @"extract_archive": @[@"path", @"destination"]
        };
        for (NSString *key in requiredByOperation[operation]) if (!arguments[key])
            return WQMCPFail(error, [NSString stringWithFormat:@"Missing required argument for %@: %@.", operation, key]);
    if ([operation isEqualToString:@"create_archive"] && ((arguments[@"path"] != nil) == (arguments[@"source"] != nil)))
            return WQMCPFail(error, @"create_archive requires exactly one source path or source argument.");
    }
    if ([name isEqualToString:@"get_change_preview"] || [name isEqualToString:@"get_change_status"]) {
        NSString *identifier = arguments[@"id"];
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
        if (!uuid || ![uuid.UUIDString isEqualToString:identifier]) return WQMCPFail(error, @"The request id is invalid.");
    }
    return YES;
}

static NSString *WQMCPResolvedPath(NSString *path)
{
    return [[path stringByStandardizingPath] stringByResolvingSymlinksInPath].stringByStandardizingPath;
}

static BOOL WQMCPPathIsOrBelow(NSString *path, NSString *root)
{
    NSString *candidate = path.lowercaseString;
    NSString *boundary = root.lowercaseString;
    if ([candidate isEqualToString:boundary]) return YES;
    NSString *prefix = [boundary hasSuffix:@"/"] ? boundary : [boundary stringByAppendingString:@"/"];
    return [candidate hasPrefix:prefix];
}

static NSArray<NSString *> *WQMCPSensitiveRoots(void)
{
    static NSArray<NSString *> *roots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *home = WQMCPResolvedPath(NSHomeDirectory());
        NSString *library = [home stringByAppendingPathComponent:@"Library"];
        NSMutableArray *privateRoots = [NSMutableArray arrayWithObject:library];
        NSString *groupID = wq_app_group();
        NSString *groupPath = groupID.length ? wq_ls_group_folders()[groupID] : nil;
        if (groupPath.length) [privateRoots addObject:WQMCPResolvedPath(groupPath)];
        roots = [privateRoots copy];
    });
    return roots;
}

static BOOL WQMCPIsSensitivePath(NSString *path)
{
    NSString *resolved = WQMCPResolvedPath(path);
    for (NSString *root in WQMCPSensitiveRoots())
        if (WQMCPPathIsOrBelow(resolved, WQMCPResolvedPath(root))) return YES;
    return NO;
}

static NSString *WQMCPOwnBundleID(void)
{
    NSString *identifier = wq_container_label(NSHomeDirectory());
    return identifier.length ? identifier : @"";
}

static void WQMCPPerformIO(void (^work)(void))
{
    const char *label = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    if (label && strcmp(label, "wqfiles.io") == 0) {
        work();
        return;
    }
    dispatch_sync(wq_io(), work);
}

static NSDictionary<NSString *, id> *WQMCPResult(NSDictionary<NSString *, id> *data)
{
    NSError *error = nil;
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:data ?: @{} options:NSJSONWritingSortedKeys error:&error];
    NSString *text = encoded ? [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding] : error.localizedDescription;
    return @{@"content": @[@{@"type": @"text", @"text": text ?: @"{}"}],
             @"structuredContent": data ?: @{}, @"isError": @NO};
}

static NSDictionary<NSString *, id> *WQMCPErrorResult(NSError *error)
{
    return @{@"content": @[@{@"type": @"text", @"text": error.localizedDescription ?: @"Request failed"}], @"isError": @YES};
}

static NSString *WQMCPCheckedPath(id raw, NSError **error)
{
    if (![raw isKindOfClass:NSString.class]) {
        WQMCPFail(error, @"A filesystem path must be a string.");
        return nil;
    }
    NSString *path = raw;
    if (!path.isAbsolutePath || !path.length || [path containsString:@"\n"] || [path containsString:@"\r"] ||
        [path containsString:@"\0"]) {
        WQMCPFail(error, @"The path must be an absolute path without control characters.");
        return nil;
    }
    for (NSString *component in path.pathComponents) {
        if ([component isEqualToString:@".."] || [component isEqualToString:@"."]) {
            WQMCPFail(error, @"Relative path components are not accepted.");
            return nil;
        }
    }
    NSString *checked = path.stringByStandardizingPath;
    if (WQMCPIsSensitivePath(checked)) {
        WQMCPFail(error, @"WQFiles credential, preference, and approval-control paths are not exposed to MCP.");
        return nil;
    }
    return checked;
}

static BOOL WQMCPRequireRead(NSError **error)
{
    return WQMCPReadAccessEnabled() || WQMCPFail(error, @"MCP read access is disabled in WQFiles settings.");
}

static NSArray<NSString *> *WQMCPKnownRoots(void)
{
    NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithArray:@[
        @"/", @"/private/var/mobile/Containers/Data/Application", @"/private/var/mobile/Containers/Data/PluginKitPlugin",
        @"/private/var/mobile/Containers/Shared/AppGroup", @"/private/var/mobile/Containers/Shared/SystemGroup",
        @"/private/var/containers/Shared/SystemGroup", @"/private/var/containers/Data/System",
        @"/private/var/mobile/Media", @"/private/var/mobile/Library"]];
    if (!wq_system_areas_reachable()) {
        [roots removeObject:@"/private/var/containers/Shared/SystemGroup"];
        [roots removeObject:@"/private/var/containers/Data/System"];
    }
    return roots;
}

static NSDictionary<NSString *, id> *WQMCPListRoots(NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSMutableArray *items = [NSMutableArray new];
    for (NSString *path in WQMCPKnownRoots()) {
        struct stat st = {0};
        BOOL exists = wq_stat(path, &st);
        [items addObject:@{@"path": path, @"exists": @(exists), @"is_directory": @(exists && S_ISDIR(st.st_mode)),
                           @"system_areas_reachable": @(wq_system_areas_reachable())}];
    }
    return @{@"roots": items, @"system_areas_reachable": @(wq_system_areas_reachable())};
}

static NSDictionary<NSString *, id> *WQMCPListContainers(NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSArray<NSString *> *containers = wq_ls_container_paths(nil);
    if (!containers) {
        WQMCPFail(error, @"WQFiles could not read the installed-app container database.");
        return nil;
    }
    wq_load_display_names();
    NSMutableArray *items = [NSMutableArray new];
    NSString *ownHome = WQMCPResolvedPath(NSHomeDirectory());
    NSUInteger appCount = 0;
    BOOL truncated = NO;
    for (NSString *container in containers) {
        NSString *canonical = WQMCPResolvedPath(container);
        if (WQMCPPathIsOrBelow(canonical, ownHome)) continue;
        NSString *bundleID = wq_container_label(container);
        [items addObject:@{@"path": container, @"kind": [container containsString:@"PluginKitPlugin"] ? @"extension" : @"app",
                           @"bundle_id": bundleID ?: @"unknown", @"name": wq_display_name(bundleID) ?: bundleID ?: container.lastPathComponent}];
        appCount++;
    }
    NSMutableDictionary<NSString *, NSString *> *groups = [wq_ls_group_folders() mutableCopy];
    NSUInteger groupCount = 0;
    for (NSString *path in groups) {
        struct stat st = {0};
        if (!wq_stat(path, &st) || !S_ISDIR(st.st_mode) || WQMCPIsSensitivePath(path)) continue;
        NSString *identifier = groups[path];
        [items addObject:@{@"path": path, @"kind": @"app_group", @"bundle_id": identifier,
                           @"name": identifier}];
        groupCount++;
    }
    return @{@"containers": items, @"app_container_count": @(appCount), @"group_container_count": @(groupCount), @"truncated": @(truncated)};
}

static NSDictionary<NSString *, id> *WQMCPListDirectory(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *path = WQMCPCheckedPath(arguments[@"path"], error);
    if (!path) return nil;
    NSString *message = nil;
    NSArray<NSString *> *names = wq_list(path, &message);
    if (!names) {
        WQMCPFail(error, message ?: @"The directory could not be listed.");
        return nil;
    }
    NSMutableArray<NSString *> *visibleNames = [NSMutableArray new];
    NSUInteger restricted = 0;
    for (NSString *name in names) {
        NSString *child = [path stringByAppendingPathComponent:name];
        if (WQMCPIsSensitivePath(child)) { restricted++; continue; }
        [visibleNames addObject:name];
    }
    NSUInteger offset = [arguments[@"offset"] unsignedIntegerValue];
    NSUInteger limit = MIN(WQMCPPageMaximum, [arguments[@"limit"] unsignedIntegerValue] ?: 200);
    NSUInteger start = MIN(offset, visibleNames.count);
    NSUInteger count = MIN(limit, visibleNames.count - start);
    NSMutableArray *items = [NSMutableArray new];
    for (NSUInteger index = start; index < start + count; index++) {
        NSString *name = visibleNames[index];
        NSString *child = [path stringByAppendingPathComponent:name];
        struct stat st = {0};
        BOOL exists = wq_stat(child, &st);
        NSMutableDictionary *item = [@{@"name": name, @"path": child, @"exists": @(exists)} mutableCopy];
        if (exists) {
            item[@"type"] = S_ISDIR(st.st_mode) ? @"directory" : S_ISREG(st.st_mode) ? @"file" : S_ISLNK(st.st_mode) ? @"symlink" : @"other";
            item[@"bytes"] = @(S_ISREG(st.st_mode) ? st.st_size : 0);
            item[@"mode"] = @(st.st_mode & 07777);
        }
        [items addObject:item];
    }
    return @{@"path": path, @"items": items, @"total_items": @(visibleNames.count), @"restricted_items": @(restricted),
             @"offset": @(start), @"has_more": @(start + count < visibleNames.count)};
}

static NSDictionary<NSString *, id> *WQMCPItemInfo(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *path = WQMCPCheckedPath(arguments[@"path"], error);
    if (!path) return nil;
    struct stat st = {0};
    if (!wq_stat(path, &st)) {
        WQMCPFail(error, @"The item does not exist or cannot be inspected.");
        return nil;
    }
    NSMutableDictionary *result = [@{@"path": path, @"type": S_ISDIR(st.st_mode) ? @"directory" : S_ISREG(st.st_mode) ? @"file" : S_ISLNK(st.st_mode) ? @"symlink" : @"other",
        @"bytes": @(S_ISREG(st.st_mode) ? st.st_size : 0), @"mode": @(st.st_mode & 07777), @"uid": @(st.st_uid), @"gid": @(st.st_gid),
        @"device": @(st.st_dev), @"inode": @(st.st_ino), @"links": @(st.st_nlink),
        @"modified_at": @(st.st_mtime), @"changed_at": @(st.st_ctime), @"readable": @(wq_stat_readable(&st))} mutableCopy];
    NSDictionary *version = wq_file_version(path);
    if (version) result[@"version"] = version;
    NSString *hint = wq_permission_hint(path, NO);
    if (hint.length) result[@"permission_hint"] = hint;
    return result;
}

static NSDictionary<NSString *, id> *WQMCPReadFile(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *path = WQMCPCheckedPath(arguments[@"path"], error);
    if (!path) return nil;
    NSUInteger maximum = MIN(WQMCPTextMaximum, MAX(1, [arguments[@"max_bytes"] unsignedIntegerValue] ?: 262144));
    NSString *message = nil;
    NSData *data = wq_read(path, maximum, &message);
    if (!data) {
        WQMCPFail(error, message ?: @"The file could not be read.");
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    struct stat st = {0};
    BOOL complete = wq_stat(path, &st) && S_ISREG(st.st_mode) && (unsigned long long)st.st_size <= data.length;
    return @{@"path": path, @"encoding": text ? @"utf8" : @"base64", @"data": text ?: [data base64EncodedStringWithOptions:0],
             @"bytes_returned": @(data.length), @"truncated": @(!complete), @"total_bytes": @(wq_stat(path, &st) && S_ISREG(st.st_mode) ? st.st_size : data.length)};
}

static NSDictionary<NSString *, id> *WQMCPReadRange(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *path = WQMCPCheckedPath(arguments[@"path"], error);
    if (!path) return nil;
    NSUInteger length = MIN(WQMCPTextMaximum, MAX(1, [arguments[@"length"] unsignedIntegerValue]));
    NSString *message = nil;
    NSData *data = wq_read_range(path, [arguments[@"offset"] unsignedLongLongValue], length, &message);
    if (!data) {
        WQMCPFail(error, message ?: @"The requested byte range could not be read.");
        return nil;
    }
    return @{@"path": path, @"offset": arguments[@"offset"] ?: @0,
             @"data_base64": [data base64EncodedStringWithOptions:0], @"bytes_returned": @(data.length)};
}

static BOOL WQMCPRootTouchesSensitive(NSString *path)
{
    NSString *resolved = WQMCPResolvedPath(path);
    for (NSString *sensitive in WQMCPSensitiveRoots()) {
        NSString *root = WQMCPResolvedPath(sensitive);
        if (WQMCPPathIsOrBelow(resolved, root) || WQMCPPathIsOrBelow(root, resolved)) return YES;
    }
    return NO;
}

static NSDictionary<NSString *, id> *WQMCPManualBoundedMeasure(NSString *root, NSUInteger budget)
{
    struct stat rootStat = {0};
    if (!wq_stat(root, &rootStat)) {
        struct stat direct = {0};
        return lstat(root.fileSystemRepresentation, &direct) != 0 && (errno == ENOENT || errno == ENOTDIR)
            ? @{@"bytes": @0, @"complete": @NO, @"state": @"missing", @"entries_examined": @0}
            : @{@"bytes": @0, @"complete": @NO, @"state": @"limited", @"entries_examined": @0};
    }
    if (!S_ISDIR(rootStat.st_mode) || S_ISLNK(rootStat.st_mode))
        return @{@"bytes": @0, @"complete": @NO, @"state": @"limited", @"entries_examined": @0};
    NSMutableArray<NSDictionary *> *queue = [NSMutableArray arrayWithObject:@{@"path": root, @"depth": @0}];
    NSMutableSet<NSString *> *visited = [NSMutableSet new];
    unsigned long long bytes = 0;
    NSUInteger cursor = 0, examined = 0;
    BOOL complete = YES;
    while (cursor < queue.count && examined < budget) {
        NSDictionary *entry = queue[cursor++];
        NSString *folder = entry[@"path"];
        NSUInteger depth = [entry[@"depth"] unsignedIntegerValue];
        struct stat folderStat = {0};
        if (!wq_stat(folder, &folderStat) || !S_ISDIR(folderStat.st_mode) || S_ISLNK(folderStat.st_mode)) { complete = NO; continue; }
        NSString *identity = [NSString stringWithFormat:@"%llu:%llu", (unsigned long long)folderStat.st_dev, (unsigned long long)folderStat.st_ino];
        if ([visited containsObject:identity]) continue;
        [visited addObject:identity];
        NSArray<NSString *> *names = wq_list(folder, NULL);
        if (!names) { complete = NO; continue; }
        for (NSString *name in names) {
            if (examined >= budget) { complete = NO; break; }
            examined++;
            NSString *path = [folder stringByAppendingPathComponent:name];
            if (WQMCPIsSensitivePath(path)) { complete = NO; continue; }
            struct stat st = {0};
            if (!wq_stat(path, &st)) { complete = NO; continue; }
            if (S_ISREG(st.st_mode) && st.st_size > 0) {
                unsigned long long size = (unsigned long long)st.st_size;
                if (ULLONG_MAX - bytes < size) { complete = NO; continue; }
                bytes += size;
            } else if (S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode)) {
                if (depth >= 32) complete = NO;
                else [queue addObject:@{@"path": path, @"depth": @(depth + 1)}];
            }
        }
    }
    if (cursor < queue.count) complete = NO;
    return @{@"bytes": @(bytes), @"complete": @(complete), @"state": complete ? @"known" : @"limited", @"entries_examined": @(examined)};
}

static NSDictionary<NSString *, id> *WQMCPBoundedMeasure(NSString *root, NSUInteger budget)
{
    if (WQMCPRootTouchesSensitive(root)) return WQMCPManualBoundedMeasure(root, budget);
    unsigned long long bytes = 0;
    wq_grant(root);
    WQMeasureResult state = wq_measure_tree(root, nil, &bytes);
    BOOL complete = state == WQMeasureResultKnown;
    NSString *label = state == WQMeasureResultKnown ? @"known" : state == WQMeasureResultMissing ? @"missing" : @"limited";
    return @{@"bytes": @(bytes), @"complete": @(complete), @"state": label, @"entries_examined": @0};
}

static NSDictionary<NSString *, id> *WQMCPMeasure(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *path = WQMCPCheckedPath(arguments[@"path"], error);
    if (!path) return nil;
    NSMutableDictionary *result = [WQMCPBoundedMeasure(path, 10000) mutableCopy];
    result[@"path"] = path;
    return result;
}

static NSDictionary<NSString *, id> *WQMCPStorageScan(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSDictionary *listed = WQMCPListContainers(error);
    if (!listed) return nil;
    NSArray<NSDictionary<NSString *, id> *> *containers = listed[@"containers"] ?: @[];
    NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray arrayWithCapacity:containers.count];
    unsigned long long totalBytes = 0;
    BOOL allComplete = YES;
    for (NSDictionary *entry in containers) {
        NSString *path = entry[@"path"];
        if (![path isKindOfClass:NSString.class]) continue;
        struct stat st = {0};
        if (!wq_stat(path, &st) || !S_ISDIR(st.st_mode)) continue;
        unsigned long long bytes = 0;
        WQMeasureResult state = wq_measure_tree(path, nil, &bytes);
        BOOL complete = state == WQMeasureResultKnown;
        if (!complete) allComplete = NO;
        if (ULLONG_MAX - totalBytes < bytes) totalBytes = ULLONG_MAX; else totalBytes += bytes;
        [rows addObject:@{@"path": path, @"kind": entry[@"kind"] ?: @"container", @"bundle_id": entry[@"bundle_id"] ?: @"unknown",
            @"name": entry[@"name"] ?: entry[@"bundle_id"] ?: path.lastPathComponent, @"bytes": @(bytes),
            @"complete": @(complete), @"state": state == WQMeasureResultKnown ? @"known" : state == WQMeasureResultMissing ? @"missing" : @"limited"}];
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        unsigned long long ab = [a[@"bytes"] unsignedLongLongValue], bb = [b[@"bytes"] unsignedLongLongValue];
        if (ab != bb) return ab > bb ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"path"] compare:b[@"path"]];
    }];
    NSUInteger offset = MIN([arguments[@"offset"] unsignedIntegerValue], rows.count);
    NSUInteger limit = MIN(WQMCPPageMaximum, MAX(1, [arguments[@"limit"] unsignedIntegerValue] ?: 100));
    NSUInteger count = MIN(limit, rows.count - offset);
    NSArray *page = [rows subarrayWithRange:NSMakeRange(offset, count)];
    return @{@"items": page, @"total_containers": @(rows.count), @"offset": @(offset), @"has_more": @(offset + count < rows.count),
             @"total_bytes": @(totalBytes), @"complete": @(allComplete), @"truncated": @NO};
}

static NSDictionary<NSString *, id> *WQMCPSearch(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSString *root = WQMCPCheckedPath(arguments[@"path"], error);
    if (!root) return nil;
    id rawQuery = arguments[@"query"];
    if (![rawQuery isKindOfClass:NSString.class] || ![rawQuery length]) {
        WQMCPFail(error, @"A non-empty search string is required.");
        return nil;
    }
    NSString *query = [rawQuery lowercaseString];
    NSUInteger limit = MIN(1000, [arguments[@"limit"] unsignedIntegerValue] ?: 100);
    NSUInteger maxDepth = MIN(128, [arguments[@"max_depth"] unsignedIntegerValue] ?: 16);
    NSUInteger const entryBudget = 200000;
    NSUInteger const directoryBudget = 50000;
    NSMutableArray<NSDictionary<NSString *, id> *> *results = [NSMutableArray new];
    NSMutableArray<NSDictionary<NSString *, id> *> *queue = [NSMutableArray arrayWithObject:@{@"path": root, @"depth": @0}];
    NSMutableSet<NSString *> *visited = [NSMutableSet new];
    BOOL complete = YES;
    NSUInteger cursor = 0, examined = 0, restricted = 0;
    while (cursor < queue.count && results.count < limit && visited.count < directoryBudget && examined < entryBudget) {
        NSDictionary *entry = queue[cursor++];
        NSString *folder = entry[@"path"];
        NSUInteger depth = [entry[@"depth"] unsignedIntegerValue];
        struct stat folderStat = {0};
        if (!wq_stat(folder, &folderStat) || !S_ISDIR(folderStat.st_mode) || S_ISLNK(folderStat.st_mode)) { complete = NO; continue; }
        NSString *key = [NSString stringWithFormat:@"%llu:%llu", (unsigned long long)folderStat.st_dev, (unsigned long long)folderStat.st_ino];
        if ([visited containsObject:key]) continue;
        [visited addObject:key];
        NSArray<NSString *> *names = wq_list(folder, NULL);
        if (!names) { complete = NO; continue; }
        for (NSString *name in names) {
            if (examined >= entryBudget) { complete = NO; break; }
            examined++;
            NSString *path = [folder stringByAppendingPathComponent:name];
            if (WQMCPIsSensitivePath(path)) { restricted++; complete = NO; continue; }
            struct stat st = {0};
            if (!wq_stat(path, &st)) { complete = NO; continue; }
            if ([[path.lastPathComponent lowercaseString] containsString:query]) {
                NSString *type = S_ISDIR(st.st_mode) ? @"directory" : S_ISREG(st.st_mode) ? @"file" : S_ISLNK(st.st_mode) ? @"symlink" : @"other";
                [results addObject:@{@"path": path, @"type": type, @"bytes": @(S_ISREG(st.st_mode) && st.st_size > 0 ? st.st_size : 0)}];
                if (results.count >= limit) { complete = NO; break; }
            }
            if (depth < maxDepth && S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode))
                [queue addObject:@{@"path": path, @"depth": @(depth + 1)}];
            else if (S_ISDIR(st.st_mode) && depth >= maxDepth) complete = NO;
        }
    }
    if (cursor < queue.count || visited.count >= directoryBudget || examined >= entryBudget) complete = NO;
    return @{@"root": root, @"query": rawQuery, @"results": results, @"complete": @(complete), @"limit": @(limit),
             @"max_depth": @(maxDepth), @"entries_examined": @(examined), @"restricted_items": @(restricted)};
}

static NSDictionary<NSString *, id> *WQMCPListCacheTargets(NSError **error)
{
    if (!WQMCPRequireRead(error)) return nil;
    NSArray<NSString *> *containers = wq_ls_container_paths(nil);
    if (!containers) {
        WQMCPFail(error, @"WQFiles could not read the app container database.");
        return nil;
    }
    NSString *ownHome = WQMCPResolvedPath(NSHomeDirectory());
    NSUInteger const containerBudget = NSUIntegerMax;
    NSUInteger const targetBudget = 2000;
    NSMutableArray *targets = [NSMutableArray new];
    NSUInteger limited = 0, scannedContainers = 0;
    unsigned long long total = 0;
    BOOL truncated = NO;
    for (NSString *container in containers) {
        if (scannedContainers >= containerBudget || targets.count >= targetBudget) { truncated = YES; break; }
        scannedContainers++;
        NSString *canonicalContainer = WQMCPResolvedPath(container);
        if (WQMCPPathIsOrBelow(canonicalContainer, ownHome)) continue;
        if (!WQCacheSafetyHasNoSymlinkAncestry(container, NO) || !wq_grant(container)) { limited++; continue; }
        NSString *bundleID = wq_container_label(container);
        if (!bundleID.length) { limited++; continue; }
        NSString *appName = wq_display_name(bundleID) ?: bundleID;
        for (NSString *relative in @[@"Library/Caches", @"tmp"]) {
            if (targets.count >= targetBudget) { truncated = YES; break; }
            NSString *path = [container stringByAppendingPathComponent:relative];
            struct stat st = {0};
            if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) continue;
            if (!WQCacheSafetyTargetMatchesContainer(path, container, relative) || WQMCPIsSensitivePath(path)) { limited++; continue; }
            NSDictionary *measurement = WQMCPBoundedMeasure(path, 500);
            if ([measurement[@"state"] isEqualToString:@"missing"]) continue;
            unsigned long long bytes = [measurement[@"bytes"] unsignedLongLongValue];
            if (ULLONG_MAX - total < bytes) { total = ULLONG_MAX; limited++; } else total += bytes;
            BOOL complete = [measurement[@"complete"] boolValue];
            if (!complete) limited++;
            [targets addObject:@{@"bundle_id": bundleID, @"app": appName, @"path": path, @"relative_path": relative,
                                 @"bytes": @(bytes), @"complete": @(complete), @"entries_examined": measurement[@"entries_examined"],
                                 @"device": @(st.st_dev), @"inode": @(st.st_ino)}];
        }
        if (truncated) break;
    }
    if (scannedContainers < containers.count) truncated = YES;
    if (truncated) limited++;
    return @{@"targets": targets, @"target_count": @(targets.count), @"bytes": @(total), @"limited_targets": @(limited),
             @"scanned_containers": @(scannedContainers), @"truncated": @(truncated), @"complete": @(limited == 0 && !truncated)};
}

static NSDictionary<NSString *, id> *WQMCPRemoteSummary(id raw)
{
    NSMutableDictionary *summary = [raw isKindOfClass:NSDictionary.class] ? [raw mutableCopy] : [NSMutableDictionary new];
    NSArray *roots = [summary[@"roots"] isKindOfClass:NSArray.class] ? summary[@"roots"] : @[];
    summary[@"root_count"] = @(roots.count);
    if (![summary[@"approval_mode"] isEqual:@"scope"]) [summary removeObjectForKey:@"roots"];
    return [summary copy];
}

static NSDictionary<NSString *, id> *WQMCPStage(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPWriteAccessEnabled()) {
        WQMCPFail(error, @"MCP file changes are disabled in WQFiles settings.");
        return nil;
    }
    if (!WQMCPReadAccessEnabled()) {
        WQMCPFail(error, @"Enable MCP Read Access before staging a change. Changes still require phone approval.");
        return nil;
    }
    NSString *operation = arguments[@"operation"];
    if (![operation isKindOfClass:NSString.class]) {
        WQMCPFail(error, @"A change operation is required.");
        return nil;
    }
    for (NSString *key in @[@"path", @"source", @"destination", @"backup_path", @"original_path"]) {
        id value = arguments[key];
        if (value && !WQMCPCheckedPath(value, error)) return nil;
    }
    NSString *ownBundleID = WQMCPOwnBundleID();
    NSString *ownGroupID = wq_app_group();
    BOOL targetsOwnApp = ownBundleID.length && ([arguments[@"bundle_id"] isEqualToString:ownBundleID] ||
        ([operation isEqualToString:@"restore_app_backup"] &&
         [[arguments[@"backup_path"] stringByDeletingLastPathComponent].lastPathComponent isEqualToString:ownBundleID]));
    BOOL targetsOwnGroup = ownGroupID.length && ([@[@"backup_group", @"clear_group_data"] containsObject:operation] &&
        [arguments[@"bundle_id"] isEqualToString:ownGroupID]);
    if (targetsOwnApp || targetsOwnGroup) {
        WQMCPFail(error, @"MCP cannot stage operations against WQFiles' own app or App Group container.");
        return nil;
    }
    NSString *message = nil;
    NSDictionary *request = WQMCPStageChange(arguments, &message);
    if (!request) {
        WQMCPFail(error, message ?: @"The change could not be staged.");
        return nil;
    }
    WQMCPNotifyPendingApproval(request[@"id"]);
    NSDictionary *summary = WQMCPRemoteSummary(request[@"summary"]);
    BOOL scope = [summary[@"approval_mode"] isEqual:@"scope"];
    return @{@"id": request[@"id"], @"operation": operation, @"status": @"pending",
             @"expires_at": request[@"expiresAt"], @"summary": summary,
             @"approval_mode": summary[@"approval_mode"] ?: @"full",
             @"approval": scope ? @"Open WQFiles and approve the scope preview. MCP cannot approve this request."
                                : @"Open WQFiles and approve the complete manifest. MCP cannot approve this request."};
}

static NSDictionary<NSString *, id> *WQMCPPreview(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPReadAccessEnabled()) {
        WQMCPFail(error, @"MCP read access is disabled in WQFiles settings.");
        return nil;
    }
    NSString *identifier = arguments[@"id"];
    NSDictionary *request = [[WQMCPApprovalStore sharedStore] requestWithID:identifier];
    if (!request) {
        WQMCPFail(error, @"No staged request has that identifier.");
        return nil;
    }
    NSUInteger offset = [arguments[@"offset"] unsignedIntegerValue];
    NSUInteger limit = MIN(WQMCPPageMaximum, MAX(1, [arguments[@"limit"] unsignedIntegerValue] ?: 100));
    NSArray *items = [[WQMCPApprovalStore sharedStore] manifestForRequest:identifier offset:offset limit:limit];
    NSUInteger total = [request[@"manifest"] count];
    return @{@"id": identifier, @"status": request[@"status"], @"summary": WQMCPRemoteSummary(request[@"summary"]),
             @"manifest": items, @"offset": @(offset), @"total_items": @(total),
             @"has_more": @(offset < total && items.count < total - offset)};
}

static NSDictionary<NSString *, id> *WQMCPStatus(NSDictionary<NSString *, id> *arguments, NSError **error)
{
    if (!WQMCPReadAccessEnabled()) {
        WQMCPFail(error, @"MCP read access is disabled in WQFiles settings.");
        return nil;
    }
    NSString *identifier = arguments[@"id"];
    NSDictionary *request = [[WQMCPApprovalStore sharedStore] requestWithID:identifier];
    if (!request) {
        WQMCPFail(error, @"No staged request has that identifier.");
        return nil;
    }
    NSMutableDictionary *result = [@{@"id": identifier, @"status": request[@"status"], @"operation": request[@"operation"],
                                     @"summary": WQMCPRemoteSummary(request[@"summary"])} mutableCopy];
    if (request[@"result"]) result[@"result"] = request[@"result"];
    return result;
}

NSDictionary<NSString *, id> *WQMCPHandleTool(NSString *name, NSDictionary<NSString *, id> *arguments, NSError **error)
{
    NSError *__autoreleasing localError = nil;
    NSError *__autoreleasing *outError = error ?: &localError;
    if (NSThread.isMainThread) {
        WQMCPFail(outError, @"MCP filesystem calls require a network background thread.");
        return WQMCPErrorResult(*outError);
    }
    if (!WQMCPValidateToolArguments(name, arguments, outError)) return WQMCPErrorResult(*outError);
    __block NSDictionary<NSString *, id> *result = nil;
    WQMCPPerformIO(^{
        if ([name isEqualToString:@"list_roots"]) result = WQMCPListRoots(outError);
        else if ([name isEqualToString:@"list_containers"]) result = WQMCPListContainers(outError);
        else if ([name isEqualToString:@"list_directory"]) result = WQMCPListDirectory(arguments, outError);
        else if ([name isEqualToString:@"get_item_info"]) result = WQMCPItemInfo(arguments, outError);
        else if ([name isEqualToString:@"read_file"]) result = WQMCPReadFile(arguments, outError);
        else if ([name isEqualToString:@"read_file_range"]) result = WQMCPReadRange(arguments, outError);
        else if ([name isEqualToString:@"measure_tree"]) result = WQMCPMeasure(arguments, outError);
        else if ([name isEqualToString:@"scan_storage"]) result = WQMCPStorageScan(arguments, outError);
        else if ([name isEqualToString:@"search_files"]) result = WQMCPSearch(arguments, outError);
        else if ([name isEqualToString:@"list_cache_targets"]) result = WQMCPListCacheTargets(outError);
        else if ([name isEqualToString:@"stage_change"]) result = WQMCPStage(arguments, outError);
        else if ([name isEqualToString:@"get_change_preview"]) result = WQMCPPreview(arguments, outError);
        else if ([name isEqualToString:@"get_change_status"]) result = WQMCPStatus(arguments, outError);
    });
    if (!result && !*outError) WQMCPFail(outError, @"The MCP tool failed safely.");
    return result ? WQMCPResult(result) : WQMCPErrorResult(*outError);
}

#if !defined(WQ_MCP_TOOLS_TESTING)
void WQMCPConfigureServer(void)
{
    WQMCPServer *server = WQMCPSharedServer();
    server.tools = WQMCPToolDefinitions();
    server.toolHandler = ^NSDictionary<NSString *, id> *(NSString *name, NSDictionary<NSString *, id> *arguments, NSError **error) {
        return WQMCPHandleTool(name, arguments, error);
    };
}
#endif
