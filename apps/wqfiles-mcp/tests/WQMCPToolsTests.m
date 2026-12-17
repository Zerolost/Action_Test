#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <sys/stat.h>
#import <string.h>
#import <stdio.h>
#import "../WQMCPTools.h"
#import "../WQMCPChanges.h"
#import "../WQAccess.h"
#import "../WQLaunchServices.h"

dispatch_queue_t wq_io(void);
void WQMCPNotifyPendingApproval(NSString *requestID);

static NSUInteger failures;
static NSUInteger stageCalls;
static NSUInteger notificationCalls;

static void check(BOOL condition, NSString *name)
{
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    }
}

NSArray<NSString *> *_Nullable wq_ls_container_paths(NSString *_Nullable storeHint)
{
    (void)storeHint;
    return @[];
}

void wq_load_display_names(void) {}
NSString *_Nullable wq_display_name(NSString *_Nullable bundleID) { return bundleID; }
NSString *_Nullable wq_container_label(NSString *path) { (void)path; return nil; }
NSDictionary<NSString *, NSString *> *wq_ls_group_folders(void) { return @{}; }
BOOL wq_system_areas_reachable(void) { return NO; }
NSString *_Nullable wq_app_group(void) { return nil; }
BOOL wq_grant(NSString *path) { (void)path; return NO; }
WQMeasureResult wq_measure_tree(NSString *dir, WQScanCancellation *cancellation, unsigned long long *bytes)
{
    (void)dir; (void)cancellation;
    if (bytes) *bytes = 0;
    return WQMeasureResultMissing;
}
BOOL wq_stat(NSString *path, struct stat *st)
{
    memset(st, 0, sizeof(*st));
    if ([path isEqualToString:NSHomeDirectory()] || [path isEqualToString:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]]) {
        st->st_mode = S_IFDIR | 0700;
        return YES;
    }
    return NO;
}
NSArray<NSString *> *_Nullable wq_list(NSString *path, NSString *_Nullable *_Nullable errorText)
{
    (void)errorText;
    return [path isEqualToString:NSHomeDirectory()] ? @[@"Library", @"Documents"] : nil;
}
BOOL wq_stat_readable(const struct stat *st) { (void)st; return YES; }
NSDictionary<NSString *, NSNumber *> *_Nullable wq_file_version(NSString *path) { (void)path; return nil; }
NSString *_Nullable wq_permission_hint(NSString *path, BOOL forWriting) { (void)path; (void)forWriting; return nil; }
NSData *_Nullable wq_read(NSString *path, NSUInteger maxBytes, NSString *_Nullable *_Nullable errorText) { (void)path; (void)maxBytes; (void)errorText; return nil; }
NSData *_Nullable wq_read_range(NSString *path, unsigned long long offset, NSUInteger length, NSString *_Nullable *_Nullable errorText) { (void)path; (void)offset; (void)length; (void)errorText; return nil; }
dispatch_queue_t wq_io(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wqfiles.io", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
NSDictionary<NSString *, id> *_Nullable WQMCPStageChange(NSDictionary<NSString *, id> *arguments, NSString *_Nullable *_Nullable errorText)
{
    (void)arguments;
    (void)errorText;
    stageCalls++;
    return @{@"id": @"4CB46E83-982B-4C48-A6E6-2B53EF125B15", @"expiresAt": @1700000900,
             @"summary": @{@"item_count": @70000, @"bytes": @50, @"roots": @[@{@"path": @"/root"}, @{@"path": @"/other"}]}};
}

static NSDictionary *runTool(NSString *name, NSDictionary *arguments)
{
    __block NSDictionary *result = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        result = WQMCPHandleTool(name, arguments, nil);
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return result;
}

void WQMCPNotifyPendingApproval(NSString *requestID)
{
    if (requestID.length) notificationCalls++;
}

static NSString *toolError(NSDictionary *result)
{
    return result[@"content"][0][@"text"];
}

int main(void)
{
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMCPReadAccessEnabled"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMCPWriteAccessEnabled"];
    check(!WQMCPReadAccessEnabled() && !WQMCPWriteAccessEnabled(), @"read and write permissions default off");
    NSArray<NSDictionary *> *tools = WQMCPToolDefinitions();
    NSMutableSet *names = [NSMutableSet new];
    for (NSDictionary *tool in tools) [names addObject:tool[@"name"]];
    check(![names containsObject:@"approve_change"] && ![names containsObject:@"reject_change"] &&
          ![names containsObject:@"cancel_change"] && ![names containsObject:@"execute_change"], @"MCP surface has no approval or execute tool");
    for (NSDictionary *tool in tools) {
        NSDictionary *schema = tool[@"inputSchema"];
        check([schema[@"additionalProperties"] isEqual:@NO], @"every tool rejects unknown JSON properties");
    }
    NSDictionary *noRead = runTool(@"list_roots", @{});
    check([noRead[@"isError"] boolValue] && [toolError(noRead) containsString:@"read access is disabled"], @"MCP read permission defaults off");
    WQMCPSetReadAccessEnabled(YES);
    NSDictionary *badExtra = runTool(@"list_directory", @{@"path": @"/tmp", @"unknown": @1});
    check([badExtra[@"isError"] boolValue] && [toolError(badExtra) containsString:@"unsupported argument"], @"rejects undeclared parameters before filesystem access");
    NSDictionary *badInteger = runTool(@"read_file", @{@"path": @"/tmp/x", @"max_bytes": @YES});
    check([badInteger[@"isError"] boolValue] && [toolError(badInteger) containsString:@"Invalid type"], @"rejects booleans where integer limits are required");
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    NSDictionary *privateRead = runTool(@"read_file", @{@"path": [library stringByAppendingPathComponent:@"Preferences/secrets.plist"]});
    check([privateRead[@"isError"] boolValue] && [toolError(privateRead) containsString:@"not exposed"], @"blocks WQFiles private Library reads");
    NSDictionary *listing = runTool(@"list_directory", @{@"path": NSHomeDirectory()});
    NSArray *items = listing[@"structuredContent"][@"items"];
    check(items.count == 1 && [items[0][@"name"] isEqual:@"Documents"], @"does not list WQFiles private Library directory");
    WQMCPSetWriteAccessEnabled(YES);
    NSUInteger before = stageCalls;
    NSDictionary *privateStage = runTool(@"stage_change", @{@"operation": @"delete", @"path": [library stringByAppendingPathComponent:@"Preferences/secrets.plist"]});
    check([privateStage[@"isError"] boolValue] && stageCalls == before, @"private write request never reaches staging");
    NSDictionary *invalidOperation = runTool(@"stage_change", @{@"operation": @"format_disk", @"path": @"/tmp/a"});
    check([invalidOperation[@"isError"] boolValue] && stageCalls == before, @"unsupported operation is not staged");
    NSDictionary *invalidArchive = runTool(@"stage_change", @{@"operation": @"create_archive", @"destination": @"/tmp/out.zip"});
    check([invalidArchive[@"isError"] boolValue] && stageCalls == before, @"archive source is required before staging");
    NSDictionary *staged = runTool(@"stage_change", @{@"operation": @"delete", @"path": @"/tmp/example"});
    NSDictionary *summary = staged[@"structuredContent"][@"summary"];
    check(![staged[@"isError"] boolValue] && stageCalls == before + 1, @"valid request stages without executing");
    check(notificationCalls == 1, @"new staged request triggers approval notification hook");
    check(summary[@"root_count"] && summary[@"roots"] == nil, @"stage response returns only bounded summary metadata");
    check(staged[@"structuredContent"][@"manifest"] == nil, @"stage does not return a large manifest");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMCPReadAccessEnabled"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMCPWriteAccessEnabled"];
    if (failures) return 1;
    puts("WQMCPToolsTests passed");
    return 0;
}
