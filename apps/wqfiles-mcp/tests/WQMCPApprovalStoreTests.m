#import <Foundation/Foundation.h>
#import <stdio.h>
#import <sys/stat.h>
#import "../WQMCPApprovalStore.h"

static NSUInteger failures;

static void check(BOOL condition, NSString *name)
{
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    }
}

static NSString *testDirectory(NSString *label)
{
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"WQMCPStore-%@-%@", label, NSUUID.UUID.UUIDString]];
}

static NSDictionary *stage(WQMCPApprovalStore *store, NSString *path)
{
    return [store stageOperation:@"delete" arguments:@{@"path": path}
                        manifest:@[@{@"path": path, @"bytes": @10}]
                         summary:@{@"item_count": @1, @"bytes": @10} error:nil];
}

static void removeDirectory(NSString *directory)
{
    [NSFileManager.defaultManager removeItemAtPath:directory error:nil];
}

int main(void)
{
    __block NSTimeInterval now = 1700000000;
    NSTimeInterval (^clock)(void) = ^NSTimeInterval { return now; };
    NSString *directory = testDirectory(@"persistent");
    NSString *isolatedDirectory = testDirectory(@"isolated");
    WQMCPApprovalStore *store = [[WQMCPApprovalStore alloc] initWithDirectory:directory clock:clock];
    WQMCPApprovalStore *isolated = [[WQMCPApprovalStore alloc] initWithDirectory:isolatedDirectory clock:clock];
    NSMutableDictionary *arguments = [@{@"path": @"/safe/item"} mutableCopy];
    NSMutableDictionary *manifestItem = [@{@"path": @"/safe/item", @"bytes": @10} mutableCopy];
    NSMutableArray *manifest = [NSMutableArray arrayWithObject:manifestItem];
    NSMutableDictionary *summary = [@{@"item_count": @1} mutableCopy];
    NSDictionary *frozen = [store stageOperation:@"delete" arguments:arguments manifest:manifest summary:summary error:nil];
    NSString *frozenID = frozen[@"id"];
    arguments[@"path"] = @"/tampered/argument";
    manifestItem[@"path"] = @"/tampered/manifest";
    summary[@"item_count"] = @999;
    check([frozenID length] == 36, @"creates a UUID request");
    check([[store requestWithID:frozenID][@"arguments"][@"path"] isEqual:@"/safe/item"], @"freezes caller-owned JSON at stage");
    check([[store manifestForRequest:frozenID offset:0 limit:1][0][@"path"] isEqual:@"/safe/item"], @"freezes manifest JSON at stage");
    check([[store requestWithID:frozenID][@"summary"][@"item_count"] isEqual:@1], @"freezes summary JSON at stage");
    check([isolated requestWithID:frozenID] == nil, @"separate persistent directories isolate requests");
    check([store claimApprovedRequest:frozenID] == nil, @"unapproved request cannot be claimed");
    check([store.pendingRequests count] == 1, @"lists only pending approvals");
    check([store manifestForRequest:frozenID offset:1 limit:1].count == 0, @"manifest pagination honors bounds");

    struct stat storeStat = {0}, recordStat = {0};
    NSString *recordPath = [directory stringByAppendingPathComponent:[frozenID stringByAppendingPathExtension:@"json"]];
    check(stat(directory.fileSystemRepresentation, &storeStat) == 0 && (storeStat.st_mode & 0777) == 0700, @"approval directory is owner-only");
    check(stat(recordPath.fileSystemRepresentation, &recordStat) == 0 && (recordStat.st_mode & 0777) == 0600, @"approval record is owner-only");
    chmod(recordPath.fileSystemRepresentation, 0644);
    check([store requestWithID:frozenID] == nil, @"rejects a record whose permissions were broadened");
    store = [[WQMCPApprovalStore alloc] initWithDirectory:directory clock:clock];
    check(stat(recordPath.fileSystemRepresentation, &recordStat) == 0 && (recordStat.st_mode & 0777) == 0600, @"restart repairs record permissions");
    check([store requestWithID:frozenID] != nil, @"pending request survives restart");

    NSDictionary *approved = stage(store, @"/safe/approved");
    NSDictionary *running = stage(store, @"/safe/running");
    NSDictionary *cancelled = stage(store, @"/safe/cancelled");
    NSDictionary *denied = stage(store, @"/safe/denied");
    check([store approveRequest:approved[@"id"] error:nil], @"phone approval transitions pending to approved");
    check(![store approveRequest:approved[@"id"] error:nil], @"approval cannot be replayed");
    check([store approveRequest:running[@"id"] error:nil], @"second approval transitions");
    NSDictionary *claimedRequest = [store claimApprovedRequest:running[@"id"]];
    check([claimedRequest[@"status"] isEqual:@"running"], @"claim requires approval and persists running");
    check([store claimApprovedRequest:running[@"id"]] == nil, @"running request cannot be claimed twice");
    NSDictionary *completed = stage(store, @"/safe/completed");
    check([store approveRequest:completed[@"id"] error:nil] && [store claimApprovedRequest:completed[@"id"]] != nil, @"approved request enters one execution");
    [store finishRequest:completed[@"id"] result:@{@"freedBytes": @30} success:YES];
    check([[store requestWithID:completed[@"id"]][@"status"] isEqual:@"completed"] &&
          [[store requestWithID:completed[@"id"]][@"result"][@"freedBytes"] isEqual:@30], @"persists terminal execution results");
    check([store cancelRequest:cancelled[@"id"] error:nil], @"app can cancel a pending request");
    check([[store requestWithID:cancelled[@"id"]][@"status"] isEqual:@"cancelled"], @"cancel state is persisted");
    check(![store cancelRequest:cancelled[@"id"] error:nil], @"cancel is one-way");
    check([store rejectRequest:denied[@"id"]], @"app can deny a pending request");
    check([[store requestWithID:denied[@"id"]][@"status"] isEqual:@"denied"], @"denied operation remains non-executable");

    NSDictionary *expired = stage(store, @"/safe/expired");
    now += 901;
    check([[store requestWithID:expired[@"id"]][@"status"] isEqual:@"expired"], @"expired preview is persisted as expired");
    check(![store approveRequest:expired[@"id"] error:nil], @"expired request cannot be approved");
    check([store claimApprovedRequest:expired[@"id"]] == nil, @"expired request cannot be claimed");

    NSDictionary *queuedAfterRestart = stage(store, @"/safe/restart-pending");
    NSDictionary *approvedForRestart = stage(store, @"/safe/restart-approved");
    NSDictionary *runningForRestart = stage(store, @"/safe/restart-running");
    check([store approveRequest:approvedForRestart[@"id"] error:nil], @"fresh approval before restart succeeds");
    check([store approveRequest:runningForRestart[@"id"] error:nil] && [store claimApprovedRequest:runningForRestart[@"id"]] != nil,
          @"fresh running request before restart succeeds");
    store = [[WQMCPApprovalStore alloc] initWithDirectory:directory clock:clock];
    check([[store requestWithID:approvedForRestart[@"id"]][@"status"] isEqual:@"interrupted"], @"approved request is interrupted after restart");
    check([[store requestWithID:runningForRestart[@"id"]][@"status"] isEqual:@"interrupted"], @"running request is interrupted after restart");
    check([store claimApprovedRequest:approvedForRestart[@"id"]] == nil, @"restart never automatically reruns approved work");
    check([[store requestWithID:queuedAfterRestart[@"id"]][@"status"] isEqual:@"pending"], @"unapproved pending work survives restart");

    NSString *capacityDirectory = testDirectory(@"capacity");
    WQMCPApprovalStore *capacity = [[WQMCPApprovalStore alloc] initWithDirectory:capacityDirectory clock:clock];
    for (NSUInteger index = 0; index < WQMCPMaximumPendingRequests; index++) {
        NSDictionary *entry = stage(capacity, [NSString stringWithFormat:@"/pending/%lu", (unsigned long)index]);
        check(entry != nil, @"accepts request while pending capacity remains");
    }
    check(stage(capacity, @"/pending/overflow") == nil, @"bounds pending approval capacity");
    removeDirectory(capacityDirectory);

    NSString *historyDirectory = testDirectory(@"history");
    WQMCPApprovalStore *history = [[WQMCPApprovalStore alloc] initWithDirectory:historyDirectory clock:clock];
    NSDictionary *oldest = nil;
    for (NSUInteger index = 0; index < WQMCPMaximumStoredRequests; index++) {
        NSDictionary *entry = stage(history, [NSString stringWithFormat:@"/history/%lu", (unsigned long)index]);
        if (index == 0) oldest = entry;
        check(entry != nil && [history rejectRequest:entry[@"id"]], @"persists bounded decision history");
        now += 1;
    }
    NSDictionary *newest = stage(history, @"/history/newest");
    check(newest != nil, @"new request retires old terminal history at capacity");
    check(history.pendingRequests.count == 1, @"history retirement does not displace pending request");
    check([history requestWithID:oldest[@"id"]] == nil, @"oldest terminal history is evicted first");
    removeDirectory(historyDirectory);

    removeDirectory(isolatedDirectory);
    removeDirectory(directory);
    if (failures) return 1;
    puts("WQMCPApprovalStoreTests passed");
    return 0;
}
