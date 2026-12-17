#import "WQMCPChanges.h"
#import "WQMCPApprovalStore.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQAppsSupport.h"
#import "WQArchive.h"
#import "WQCacheSafety.h"
#import "WQLaunchServices.h"
#import "WQTrash.h"
#import "WQLocalization.h"
#ifndef WQ_MCP_CHANGES_TESTING
#import "WQMCPTools.h"
#import "WQApps.h"
#import "WQCache.h"
#import "WQUI.h"
#else
BOOL WQMCPReadAccessEnabled(void);
BOOL WQMCPWriteAccessEnabled(void);
BOOL wq_deleting_allowed(void);
dispatch_queue_t wq_io(void);
NSArray<NSDictionary *> *wq_cache_custom_targets_for_mcp(void);
NSDictionary *wq_mcp_execute_app_operation(NSString *, NSDictionary *, NSString **);
#endif
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <unistd.h>

#ifdef WQ_MCP_CHANGES_TESTING
static WQMCPApprovalStore *WQMCPTestStore;
#endif

static WQMCPApprovalStore *WQMCPStore(void)
{
#ifdef WQ_MCP_CHANGES_TESTING
  return WQMCPTestStore ?: [WQMCPApprovalStore sharedStore];
#else
  return [WQMCPApprovalStore sharedStore];
#endif
}

#ifdef WQ_MCP_CHANGES_TESTING
void WQMCPChangesSetStoreForTesting(WQMCPApprovalStore *store)
{
  WQMCPTestStore = store;
}
#endif

static NSUInteger const WQMCPTreeLimit = 50000;
static NSUInteger const WQMCPDepthLimit = 128;
static NSUInteger const WQMCPDataLimit = 1024 * 1024;
static NSUInteger const WQMCPFullManifestItemLimit = 200;
static unsigned long long const WQMCPFullManifestByteLimit = 50ULL * 1024 * 1024;
static BOOL WQMCPHasSQLiteSet(NSArray *manifest);

static BOOL WQMCPFail(NSString **error, NSString *message)
{
  if (error) *error = message;
  return NO;
}

static NSString *WQMCPCleanPath(id value)
{
  if (![value isKindOfClass:NSString.class]) return nil;
  NSString *path = value;
  if (!path.isAbsolutePath || path.length < 2 ||
      [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
  for (NSString *part in [[path substringFromIndex:1] componentsSeparatedByString:@"/"]) {
    if (!part.length || [part isEqual:@"."] || [part isEqual:@".."]) return nil;
  }
  return WQCanonicalVarPath(path);
}

static BOOL WQMCPWithin(NSString *path, NSString *root)
{
  return [path isEqual:root] || [path hasPrefix:[root stringByAppendingString:@"/"]];
}

static BOOL WQMCPOrdinaryPath(NSString *path)
{
  if (!path || wq_is_backup_storage_path(path) || [path.lastPathComponent isEqual:kWQContainerMetadataName]) return NO;
  NSString *home = WQCanonicalVarPath(NSHomeDirectory().stringByResolvingSymlinksInPath);
  NSString *documents = [home stringByAppendingPathComponent:@"Documents"];
  return !WQMCPWithin(home, path) && (!WQMCPWithin(path, home) || WQMCPWithin(path, documents));
}

static NSDictionary *WQMCPSnapshot(const struct stat *st)
{
  return @{@"device": @(st->st_dev), @"inode": @(st->st_ino), @"size": @(st->st_size),
    @"modifiedSeconds": @(st->st_mtimespec.tv_sec), @"modifiedNanoseconds": @(st->st_mtimespec.tv_nsec),
    @"changedSeconds": @(st->st_ctimespec.tv_sec), @"changedNanoseconds": @(st->st_ctimespec.tv_nsec)};
}

static BOOL WQMCPMatches(NSDictionary *item, const struct stat *st, BOOL version)
{
  return [item[@"identity"] isEqual:wq_identity_for_stat(st)] &&
    (!version || [item[@"version"] isEqual:WQMCPSnapshot(st)]) &&
    (!item[@"mode"] || [item[@"mode"] unsignedIntValue] == (st->st_mode & 07777));
}

static BOOL WQMCPAppendManifest(NSString *path, BOOL recursive, NSString *action,
    NSMutableDictionary<NSString *, NSDictionary *> *items, NSUInteger depth, NSString **error)
{
  if (depth > WQMCPDepthLimit || items.count >= WQMCPTreeLimit)
    return WQMCPFail(error, @"The complete preview exceeds 50000 items or 128 directory levels. Narrow the operation.");
  wq_grant(path);
  if (depth == 0) wq_grant(path.stringByDeletingLastPathComponent);
  struct stat before;
  BOOL metadata = [path.lastPathComponent isEqual:kWQContainerMetadataName];
  if (!wq_stat(path, &before)) {
    if (metadata) {
      items[path] = @{@"path": path, @"type": @"preserved_metadata", @"bytes": @0, @"action": @"preserve_metadata"};
      return YES;
    }
    return WQMCPFail(error, [@"Cannot inspect the complete preview: " stringByAppendingString:path]);
  }
  NSString *kind = S_ISREG(before.st_mode) ? @"file" : S_ISDIR(before.st_mode) ? @"directory" : S_ISLNK(before.st_mode) ? @"symlink" : @"special";
  if ([kind isEqual:@"special"]) return WQMCPFail(error, @"Special files are not supported in MCP changes; use the phone file browser.");
  NSMutableDictionary *item = [@{@"path": path, @"type": kind, @"bytes": @(S_ISREG(before.st_mode) && before.st_size > 0 ? before.st_size : 0),
    @"identity": wq_identity_for_stat(&before), @"version": WQMCPSnapshot(&before), @"mode": @(before.st_mode & 07777),
    @"action": metadata ? @"preserve_metadata" : action} mutableCopy];
  if (S_ISREG(before.st_mode)) {
    NSDictionary *apiVersion = wq_file_version(path);
    if (apiVersion) item[@"api_version"] = apiVersion;
  }
  NSDictionary *existing = items[path];
  if (existing && ![existing isEqual:item]) return WQMCPFail(error, @"Overlapping targets have conflicting actions. Narrow the operation.");
  items[path] = item;
  if (!recursive || !S_ISDIR(before.st_mode) || metadata) return YES;
  NSArray<NSString *> *names = wq_list(path, error);
  if (!names) return NO;
  for (id name in [names sortedArrayUsingSelector:@selector(compare:)]) {
    if (![name isKindOfClass:NSString.class] || ![name length] || [name containsString:@"/"] ||
        [name isEqual:@"."] || [name isEqual:@".."] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
      return WQMCPFail(error, @"A directory contains an unsupported filename; no partial preview was queued.");
    if (!WQMCPAppendManifest([path stringByAppendingPathComponent:name], YES, action, items, depth + 1, error)) return NO;
  }
  struct stat after;
  if (!wq_stat(path, &after) || ![WQMCPSnapshot(&before) isEqual:WQMCPSnapshot(&after)])
    return WQMCPFail(error, @"A folder changed during preview. Stop the other app and request a fresh preview.");
  return YES;
}

static BOOL WQMCPAddAncestors(NSString *path, NSMutableDictionary *parents, NSString **error)
{
  NSString *parent = path.stringByDeletingLastPathComponent;
  if (!WQCacheSafetyHasNoSymlinkAncestry(parent, NO))
    return WQMCPFail(error, @"A path ancestor is a symbolic link or cannot be verified without following links.");
  while (parent.length) {
    struct stat st;
    if (!wq_stat(parent, &st) || !S_ISDIR(st.st_mode))
      return WQMCPFail(error, @"An ancestor is missing, inaccessible, or a symbolic link.");
    NSDictionary *identity = wq_identity_for_stat(&st);
    if (parents[parent] && ![parents[parent] isEqual:identity]) return WQMCPFail(error, @"An ancestor changed during preview.");
    parents[parent] = identity;
    if ([parent isEqual:@"/"]) break;
    parent = parent.stringByDeletingLastPathComponent;
  }
  return YES;
}

static BOOL WQMCPAddRoot(NSString *path, BOOL recursive, BOOL preserve, BOOL backupStorage,
    NSString *action, NSMutableArray *roots, NSMutableDictionary *parents, NSString **error)
{
  if (!path || (!backupStorage && !WQMCPOrdinaryPath(path)) || !WQMCPAddAncestors(path, parents, error))
    return WQMCPFail(error, @"The selected path is invalid, protected, or has unsafe ancestry.");
  wq_grant(path);
  struct stat st;
  if (!wq_stat(path, &st))
    return WQMCPFail(error, @"The selected path cannot be inspected.");
  NSMutableDictionary *root = [@{@"path": path, @"recursive": @(recursive), @"preserve_root": @(preserve), @"action": action,
    @"identity": wq_identity_for_stat(&st), @"mode": @(st.st_mode & 07777)} mutableCopy];
  if (S_ISREG(st.st_mode)) {
    NSDictionary *apiVersion = wq_file_version(path);
    if (apiVersion) root[@"api_version"] = apiVersion;
    root[@"version"] = WQMCPSnapshot(&st);
  }
  [roots addObject:root];
  return YES;
}

static BOOL WQMCPAbsent(NSString *path, NSMutableArray *absent, NSMutableDictionary *parents, NSString **error)
{
  if (!WQMCPOrdinaryPath(path) || !WQMCPAddAncestors(path, parents, error))
    return WQMCPFail(error, @"The new path or its parent is invalid, missing, or protected.");
  struct stat st;
  if (wq_stat(path, &st) || errno != ENOENT) return WQMCPFail(error, @"The destination exists or its absence cannot be verified.");
  [absent addObject:path];
  return YES;
}

static BOOL WQMCPAbsentRestoration(NSString *path, NSMutableArray *absent, NSMutableDictionary *parents, NSString **error)
{
  if (!path || wq_is_backup_storage_path(path) || [path.lastPathComponent isEqual:kWQContainerMetadataName] ||
      !WQMCPAddAncestors(path, parents, error))
    return WQMCPFail(error, @"The original restore parent is missing, protected, or has unsafe ancestry.");
  struct stat st;
  if (wq_stat(path, &st) || errno != ENOENT) return WQMCPFail(error, @"The original restore path exists or its absence cannot be verified.");
  [absent addObject:path];
  return YES;
}

static NSArray *WQMCPCollect(NSArray *roots, NSArray *absent, NSString **error)
{
  NSMutableDictionary<NSString *, NSDictionary *> *items = [NSMutableDictionary new];
  for (NSDictionary *root in roots) {
    if (!WQMCPAppendManifest(root[@"path"], [root[@"recursive"] boolValue], root[@"action"], items, 0, error)) return nil;
  }
  for (NSString *path in absent) {
    struct stat st;
    if (wq_stat(path, &st) || errno != ENOENT) { WQMCPFail(error, @"A destination appeared after preview."); return nil; }
    if (items[path]) { WQMCPFail(error, @"Source and destination scopes overlap."); return nil; }
    items[path] = @{@"path": path, @"type": @"missing", @"bytes": @0, @"action": @"create"};
  }
  if (items.count > WQMCPTreeLimit) { WQMCPFail(error, @"The full manifest exceeds 50000 items."); return nil; }
  return [items.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    return [a[@"path"] compare:b[@"path"]];
  }];
}

static BOOL WQMCPValidateParents(NSDictionary *parents, NSString **error)
{
  for (NSString *path in parents) {
    struct stat st;
    if (!wq_stat(path, &st) || !S_ISDIR(st.st_mode) || ![parents[path] isEqual:wq_identity_for_stat(&st)])
      return WQMCPFail(error, @"An ancestor changed after preview. Request a fresh preview.");
  }
  return YES;
}

static BOOL WQMCPDeleting(NSString *operation)
{
  return [@[@"delete", @"delete_tree", @"clean_app_caches", @"clean_all_caches", @"clear_app_data", @"clear_group_data", @"purge_backup"] containsObject:operation];
}

static BOOL WQMCPPermissions(NSString *operation, NSString **error)
{
  if (!WQMCPReadAccessEnabled() || !WQMCPWriteAccessEnabled())
    return WQMCPFail(error, @"Enable both MCP Read Access and MCP Change Access. Phone approval is still required.");
  if (WQMCPDeleting(operation) && !wq_deleting_allowed())
    return WQMCPFail(error, WQLocalized(@"Turn on Allow Deleting on the start screen of WQ Files to delete, clear or clean."));
  return YES;
}

static NSDictionary *WQMCPContainer(NSString *path, NSString *identifier)
{
  NSString *clean = WQMCPCleanPath(path);
  NSString *home = WQCanonicalVarPath(NSHomeDirectory().stringByResolvingSymlinksInPath);
  struct stat st;
  if (!clean || [clean isEqual:home] || [identifier isEqual:NSBundle.mainBundle.bundleIdentifier] ||
      !wq_grant(clean) || !WQCacheSafetyHasNoSymlinkAncestry(clean, NO) ||
      !wq_stat(clean, &st) || !S_ISDIR(st.st_mode) || ![wq_container_label(clean) isEqual:identifier]) return nil;
  return @{@"container": clean, @"bundle_id": identifier, @"identity": wq_identity_for_stat(&st)};
}

static NSDictionary *WQMCPFindContainer(NSString *identifier, BOOL group, NSString **error)
{
  if (!WQAppsSupportBundleIDValid(identifier) || (group && !WQAppsSupportIsGroupID(identifier))) {
    WQMCPFail(error, @"A valid app or App Group identifier is required.");
    return nil;
  }
  NSDictionary *groups = group ? wq_ls_group_folders() : nil;
  NSArray *paths = group ? [groups.allKeys sortedArrayUsingSelector:@selector(compare:)] : wq_ls_container_paths(nil);
  for (NSString *path in paths) {
    if (group ? ![groups[path] isEqual:identifier] : ![path containsString:@"/Containers/Data/Application/"]) continue;
    NSDictionary *container = WQMCPContainer(path, identifier);
    if (container) return container;
  }
  WQMCPFail(error, @"No accessible, verified container was found. Open Apps and complete its scan first.");
  return nil;
}

static BOOL WQMCPAddCaches(NSString *bundleID, NSMutableArray *roots, NSMutableDictionary *parents,
    NSMutableArray *containers, NSString **error)
{
  NSArray *paths = wq_ls_container_paths(nil);
  if (!paths) return WQMCPFail(error, @"The installed-container list is unavailable. Open Apps and complete its scan first.");
  NSMutableArray *targets = [NSMutableArray new];
  NSMutableSet *seen = [NSMutableSet new];
  NSString *home = WQCanonicalVarPath(NSHomeDirectory().stringByResolvingSymlinksInPath);
  for (NSString *raw in paths) {
    NSString *path = WQMCPCleanPath(raw);
    NSString *identifier = path ? wq_container_label(path) : nil;
    if (!identifier.length || [path isEqual:home] || [identifier isEqual:NSBundle.mainBundle.bundleIdentifier] ||
        (bundleID && ![identifier isEqual:bundleID]) || [seen containsObject:path]) continue;
    NSDictionary *container = WQMCPContainer(path, identifier);
    if (!container) {
      if (bundleID) return WQMCPFail(error, @"A selected app container cannot be verified; no partial cleanup was queued.");
      continue;
    }
    [seen addObject:path];
    [containers addObject:container];
    NSMutableArray *relativePaths = [NSMutableArray arrayWithArray:@[@"Library/Caches", @"tmp"]];
    NSMutableDictionary *fileTargets = [NSMutableDictionary new];
    for (NSDictionary *custom in wq_cache_custom_targets_for_mcp()) {
      NSString *relative = custom[@"path"];
      if (![custom[@"bundle"] isEqual:identifier] || ![custom[@"auto"] boolValue]) continue;
      if (!WQCacheCustomRelativeValid(relative)) return WQMCPFail(error, @"A custom cache target is invalid.");
      [relativePaths addObject:relative];
      fileTargets[relative] = @([custom[@"file"] boolValue]);
    }
    for (NSString *relative in relativePaths) {
      NSString *target = [path stringByAppendingPathComponent:relative];
      if (!WQCacheSafetyTargetMatchesContainer(target, path, relative))
        return WQMCPFail(error, @"A selected cache path contains a symbolic link or changed ancestry.");
      struct stat st;
      if (!wq_stat(target, &st)) {
        if (errno == ENOENT) continue;
        return WQMCPFail(error, @"A selected cache path could not be inspected completely.");
      }
      BOOL file = [fileTargets[relative] boolValue];
      if (file ? !S_ISREG(st.st_mode) : !S_ISDIR(st.st_mode))
        return WQMCPFail(error, @"A cache target has an unexpected file type.");
      [targets addObject:@{@"path": target, @"file": @(file), @"container": container}];
    }
  }
  [targets sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"path"] compare:b[@"path"]]; }];
  NSMutableArray<NSString *> *accepted = [NSMutableArray new];
  for (NSDictionary *target in targets) {
    NSString *path = target[@"path"];
    BOOL overlap = NO;
    for (NSString *ancestor in accepted) if (WQMCPWithin(path, ancestor)) { overlap = YES; break; }
    if (overlap) continue;
    if (!WQMCPAddRoot(path, ![target[@"file"] boolValue], ![target[@"file"] boolValue], NO, @"delete", roots, parents, error)) return NO;
    NSMutableDictionary *root = [roots.lastObject mutableCopy];
    root[@"container"] = target[@"container"];
    [roots replaceObjectAtIndex:roots.count - 1 withObject:root];
    [accepted addObject:path];
  }
  return roots.count > 0 || WQMCPFail(error, @"No fully accessible cache targets were found. Nothing was queued.");
}

static NSArray *WQMCPManifest(NSDictionary *arguments, NSString *operation, NSString **error)
{
  NSArray *collected = WQMCPCollect(arguments[@"roots"], arguments[@"absent"], error);
  if (!collected) return nil;
  NSMutableArray *manifest = [NSMutableArray arrayWithCapacity:collected.count];
  for (NSDictionary *item in collected) {
    NSMutableDictionary *copy = [item mutableCopy];
    NSString *owner = nil;
    for (NSDictionary *root in arguments[@"roots"] ?: @[]) {
      if (!WQMCPWithin(item[@"path"], root[@"path"])) continue;
      NSDictionary *container = root[@"container"];
      if ([container isKindOfClass:NSDictionary.class] && [container[@"bundle_id"] isKindOfClass:NSString.class]) owner = container[@"bundle_id"];
      if (owner) break;
    }
    if (!owner) {
      for (NSDictionary *container in arguments[@"containers"] ?: @[]) {
        if (WQMCPWithin(item[@"path"], container[@"container"]) && [container[@"bundle_id"] isKindOfClass:NSString.class]) {
          owner = container[@"bundle_id"];
          break;
        }
      }
    }
    if (owner) {
      copy[@"app_bundle_id"] = owner;
      NSString *displayName = wq_display_name(owner);
      if (displayName.length) copy[@"app_name"] = displayName;
    }
    [manifest addObject:copy];
  }
  NSMutableDictionary<NSString *, NSDictionary *> *merged = [NSMutableDictionary new];
  for (NSDictionary *item in manifest) merged[item[@"path"]] = item;
  if ([operation isEqual:@"copy"]) {
    NSString *source = arguments[@"source"], *destination = arguments[@"destination"];
    for (NSDictionary *item in manifest) {
      NSString *path = item[@"path"];
      if (![path isEqual:source] && !WQMCPWithin(path, source)) continue;
      if ([item[@"action"] isEqual:@"preserve_metadata"]) continue;
      NSString *suffix = [path isEqual:source] ? @"" : [path substringFromIndex:source.length];
      NSString *target = [destination stringByAppendingString:suffix];
      merged[target] = @{@"path": target, @"type": item[@"type"], @"bytes": item[@"bytes"], @"action": @"create", @"source_path": path};
    }
  }
  if ([operation isEqual:@"restore_recently_deleted"]) {
    NSDictionary *source = merged[arguments[@"backup_path"]];
    NSDictionary *target = merged[arguments[@"original_path"]];
    if ([source[@"type"] isEqual:@"file"] && [target[@"type"] isEqual:@"missing"]) {
      NSMutableDictionary *restored = [target mutableCopy];
      restored[@"type"] = @"file";
      restored[@"bytes"] = source[@"bytes"] ?: @0;
      restored[@"action"] = @"restore";
      restored[@"source_path"] = arguments[@"backup_path"];
      NSString *bundleID = wq_container_label([arguments[@"original_path"] stringByDeletingLastPathComponent]);
      if (bundleID.length) {
        restored[@"app_bundle_id"] = bundleID;
        NSString *displayName = wq_display_name(bundleID);
        if (displayName.length) restored[@"app_name"] = displayName;
      }
      merged[arguments[@"original_path"]] = restored;
    }
  }
  if (merged.count > WQMCPTreeLimit) { WQMCPFail(error, @"The full input/output manifest exceeds 50000 items."); return nil; }
  return [merged.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"path"] compare:b[@"path"]]; }];
}

static BOOL WQMCPManifestLimitError(NSString *message)
{
  return [message isKindOfClass:NSString.class] &&
    ([message hasPrefix:@"The complete preview exceeds"] || [message hasPrefix:@"The full manifest exceeds"] ||
     [message hasPrefix:@"The full input/output manifest exceeds"]);
}

static NSString *WQMCPOwnerForPath(NSString *path, NSArray *roots, NSArray *containers)
{
  for (NSDictionary *root in roots) {
    NSDictionary *container = root[@"container"];
    NSString *rootPath = [root[@"path"] isKindOfClass:NSString.class] ? root[@"path"] : @"";
    if ([container isKindOfClass:NSDictionary.class] && WQMCPWithin(path, rootPath) &&
        [container[@"bundle_id"] isKindOfClass:NSString.class]) return container[@"bundle_id"];
  }
  for (NSDictionary *container in containers) {
    NSString *containerPath = [container[@"container"] isKindOfClass:NSString.class] ? container[@"container"] : @"";
    if (containerPath.length && WQMCPWithin(path, containerPath) &&
        [container[@"bundle_id"] isKindOfClass:NSString.class]) return container[@"bundle_id"];
  }
  return nil;
}

static NSArray *WQMCPRootSummaries(NSDictionary *args, NSArray *manifest, NSUInteger *totalCount,
    unsigned long long *totalBytes, BOOL *complete)
{
  NSMutableArray *result = [NSMutableArray new];
  NSUInteger total = 0;
  unsigned long long bytes = 0;
  BOOL allComplete = YES;
  NSArray *roots = [args[@"roots"] isKindOfClass:NSArray.class] ? args[@"roots"] : @[];
  NSArray *containers = [args[@"containers"] isKindOfClass:NSArray.class] ? args[@"containers"] : @[];
  for (NSDictionary *root in roots) {
    NSString *path = [root[@"path"] isKindOfClass:NSString.class] ? root[@"path"] : @"";
    NSUInteger count = 0;
    unsigned long long size = 0;
    BOOL rootComplete = YES;
    if (manifest) {
      for (NSDictionary *item in manifest) {
        if (!WQMCPWithin([item[@"path"] isKindOfClass:NSString.class] ? item[@"path"] : @"", path)) continue;
        count++;
        size += [item[@"bytes"] unsignedLongLongValue];
      }
    } else {
      struct stat st;
      if (wq_stat(path, &st)) {
        if (S_ISDIR(st.st_mode) && [root[@"recursive"] boolValue]) {
          WQTreeCount c = wq_tree_count(path, WQMCPTreeLimit);
          count = c.regular + c.other + 1;
          size = c.bytes;
          rootComplete = c.state == WQTreeCountExact;
        } else {
          count = 1;
          size = S_ISREG(st.st_mode) ? (unsigned long long)st.st_size : 0;
        }
      } else {
        rootComplete = NO;
      }
    }
    NSMutableDictionary *entry = [@{@"path": path, @"item_count": @(count), @"bytes": @(size),
      @"complete": @(rootComplete)} mutableCopy];
    NSString *owner = WQMCPOwnerForPath(path, roots, containers);
    if (owner) {
      entry[@"app_bundle_id"] = owner;
      NSString *name = wq_display_name(owner);
      if (name.length) entry[@"app_name"] = name;
    }
    [result addObject:entry];
    total = NSUIntegerMax - total < count ? NSUIntegerMax : total + count;
    bytes = ULLONG_MAX - bytes < size ? ULLONG_MAX : bytes + size;
    if (!rootComplete) allComplete = NO;
  }
  if (totalCount) *totalCount = total;
  if (totalBytes) *totalBytes = bytes;
  if (complete) *complete = allComplete;
  return result;
}

static NSData *WQMCPData(NSDictionary *arguments, NSString **error)
{
  id raw = arguments[@"data"] ?: arguments[@"data_base64"];
  NSString *encoding = arguments[@"encoding"] ?: (arguments[@"data_base64"] ? @"base64" : @"utf8");
  NSData *data = nil;
  if ([raw isKindOfClass:NSString.class] && [encoding isKindOfClass:NSString.class]) {
    if ([encoding isEqual:@"utf8"]) data = [raw dataUsingEncoding:NSUTF8StringEncoding];
    else if ([encoding isEqual:@"base64"] && [raw length] <= 4 * ((WQMCPDataLimit + 2) / 3))
      data = [[NSData alloc] initWithBase64EncodedString:raw options:0];
  }
  if (!data || data.length > WQMCPDataLimit) WQMCPFail(error, @"Provide data with utf8 or base64 encoding, at most 1 MiB.");
  return data.length <= WQMCPDataLimit ? data : nil;
}

NSDictionary<NSString *, id> *WQMCPStageChange(NSDictionary<NSString *, id> *arguments, NSString **error)
{
  if (error) *error = nil;
  if (![arguments isKindOfClass:NSDictionary.class]) { WQMCPFail(error, @"Change arguments must be an object."); return nil; }
  NSString *operation = [arguments[@"operation"] isKindOfClass:NSString.class] ? arguments[@"operation"] : @"";
  NSArray *supported = @[@"create_file", @"create_folder", @"write_file", @"patch_file", @"copy", @"move", @"rename", @"delete", @"delete_tree", @"chmod",
    @"clean_app_caches", @"clean_all_caches", @"clear_app_data", @"clear_group_data", @"backup_app", @"backup_group", @"restore_app_backup",
    @"purge_backup", @"restore_recently_deleted", @"create_archive", @"extract_archive"];
  if (![supported containsObject:operation]) {
    WQMCPFail(error, @"Unsupported change operation.");
    return nil;
  }
  if (!WQMCPPermissions(operation, error)) return nil;
  NSMutableDictionary *args = [NSMutableDictionary new];
  NSMutableArray *roots = [NSMutableArray new], *absent = [NSMutableArray new], *containers = [NSMutableArray new];
  NSMutableDictionary *parents = [NSMutableDictionary new];
  BOOL forceScope = NO;
  NSString *path = WQMCPCleanPath(arguments[@"path"]);
  NSString *bundleID = [arguments[@"bundle_id"] isKindOfClass:NSString.class] ? arguments[@"bundle_id"] : nil;
  NSData *data = nil;
  BOOL caches = [operation isEqual:@"clean_app_caches"] || [operation isEqual:@"clean_all_caches"];
  if (caches) {
    if ([operation isEqual:@"clean_app_caches"] && !WQAppsSupportBundleIDValid(bundleID)) {
      WQMCPFail(error, @"clean_app_caches requires a valid bundle_id; use clean_all_caches explicitly for all apps."); return nil;
    }
    if (!WQMCPAddCaches([operation isEqual:@"clean_all_caches"] ? nil : bundleID, roots, parents, containers, error)) return nil;
  } else if ([@[@"backup_app", @"backup_group", @"clear_app_data", @"clear_group_data"] containsObject:operation]) {
    BOOL clear = [operation isEqual:@"clear_app_data"] || [operation isEqual:@"clear_group_data"];
    BOOL group = [operation isEqual:@"backup_group"] || [operation isEqual:@"clear_group_data"];
    NSDictionary *container = WQMCPFindContainer(bundleID, group, error);
    if (!container) return nil;
    [containers addObject:container];
    args[@"bundle_id"] = bundleID;
    args[@"container"] = container[@"container"];
    args[@"container_identity"] = container[@"identity"];
    NSString *root = container[@"container"];
    if (group) {
      if (!WQMCPAddRoot(root, YES, YES, NO, clear ? @"delete" : @"read", roots, parents, error)) return nil;
    } else {
      if (!WQMCPAddRoot(root, NO, YES, NO, @"precondition", roots, parents, error)) return nil;
      NSArray *parts = clear ? @[@"Documents", @"Library", @"tmp"] : @[@"Documents", @"Library"];
      for (NSString *part in parts) {
        NSString *target = [root stringByAppendingPathComponent:part];
        struct stat st;
        if (!wq_stat(target, &st)) {
          if (errno != ENOENT || !WQMCPAbsent(target, absent, parents, error)) return nil;
          continue;
        }
        if (!S_ISDIR(st.st_mode) || !WQMCPAddRoot(target, YES, YES, NO,
            clear ? @"delete" : @"read", roots, parents, error)) return nil;
      }
    }
  } else if ([operation isEqual:@"restore_app_backup"]) {
    NSString *backup = WQMCPCleanPath(arguments[@"backup_path"]);
    NSString *identifier = backup.stringByDeletingLastPathComponent.lastPathComponent;
    NSString *backupStore = WQCanonicalVarPath([wq_app_backup_root() stringByStandardizingPath]);
    struct stat backupStat;
    if (!backup || !WQAppsSupportBundleIDValid(identifier) ||
        ![backup hasPrefix:[backupStore stringByAppendingString:@"/"]] ||
        ![backup.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent isEqual:backupStore] ||
        !wq_stat(backup, &backupStat) || !S_ISDIR(backupStat.st_mode)) {
      WQMCPFail(error, @"restore_app_backup requires an app or App Group backup folder inside the WQFiles app backup store.");
      return nil;
    }
    BOOL group = WQAppsSupportIsGroupID(identifier);
    NSDictionary *container = WQMCPFindContainer(identifier, group, error);
    if (!container) return nil;
    [containers addObject:container];
    if (!WQMCPAddRoot(backup, YES, YES, YES, @"read", roots, parents, error) ||
        !WQMCPAddRoot(container[@"container"], NO, YES, NO, @"precondition", roots, parents, error)) return nil;
    args[@"backup_path"] = backup;
    args[@"bundle_id"] = identifier;
    args[@"container"] = container[@"container"];
    args[@"container_identity"] = container[@"identity"];
  } else if ([operation isEqual:@"extract_archive"]) {
    struct stat zipStat;
    if (!path || !WQMCPOrdinaryPath(path) || !wq_stat(path, &zipStat) || !S_ISREG(zipStat.st_mode)) {
      WQMCPFail(error, @"extract_archive requires an accessible regular ZIP file.");
      return nil;
    }
    NSString *destination = WQMCPCleanPath(arguments[@"destination"]);
    if (!destination || !WQMCPOrdinaryPath(destination) || !WQMCPAbsent(destination, absent, parents, error)) return nil;
    if (!WQMCPAddRoot(path, NO, YES, NO, @"read", roots, parents, error)) return nil;
    args[@"path"] = path;
    args[@"destination"] = destination;
    forceScope = YES;
  } else if ([operation isEqual:@"purge_backup"]) {
    if (!path || !wq_backup_unit_deletable(path) || !WQMCPAddRoot(path, YES, NO, YES, @"delete", roots, parents, error)) {
      if (error && !*error) *error = @"Select one recognized backup unit, not the backup store itself.";
      return nil;
    }
    args[@"path"] = path;
  } else if ([operation isEqual:@"restore_recently_deleted"]) {
    NSString *backup = WQMCPCleanPath(arguments[@"backup_path"]);
    NSString *original = WQMCPCleanPath(arguments[@"original_path"] ?: arguments[@"destination"]);
    WQDeletedItem *selected = nil;
    NSString *problem = nil;
    for (WQDeletedItem *item in wq_recently_deleted_checked(&problem))
      if ([item.backupPath isEqual:backup] && [item.originalPath isEqual:original]) { selected = item; break; }
    struct stat backupStat;
    if (!selected || !wq_stat(backup, &backupStat) || !S_ISREG(backupStat.st_mode) || backupStat.st_size < 0 ||
        selected.size != (unsigned long long)backupStat.st_size ||
        !WQMCPAddRoot(backup, NO, YES, YES, @"read", roots, parents, error) ||
        !WQMCPAbsentRestoration(original, absent, parents, error)) {
      if (error && !*error) *error = problem ?: @"Only a verified single recently-deleted file with an existing original parent can be restored by MCP.";
      return nil;
    }
    NSData *header = wq_read_range(backup, 0, 16, error);
    if (!header || (header.length == 16 && memcmp(header.bytes, "SQLite format 3\0", 16) == 0) || wq_sqlite_is_companion(original.lastPathComponent)) {
      WQMCPFail(error, @"Restore SQLite database sets in the phone Recently Deleted UI; their implicit sidecar changes need a separate preview."); return nil;
    }
    args[@"backup_path"] = backup;
    args[@"original_path"] = original;
  } else {
    BOOL transfer = [@[@"copy", @"move", @"create_archive"] containsObject:operation];
    if (transfer) path = WQMCPCleanPath(arguments[@"source"] ?: arguments[@"path"]);
    if (!WQMCPOrdinaryPath(path)) { WQMCPFail(error, @"The selected path is invalid or protected backup/app-private storage."); return nil; }
    args[@"path"] = path;
    if ([@[@"create_file", @"create_folder"] containsObject:operation]) {
      if (!WQMCPAbsent(path, absent, parents, error)) return nil;
    } else {
      BOOL recursive = [@[@"delete_tree", @"copy", @"move", @"rename", @"create_archive"] containsObject:operation];
      NSString *action = [operation isEqual:@"delete_tree"] || [operation isEqual:@"delete"] ? @"delete" :
        [operation isEqual:@"copy"] ? @"copy" : [operation isEqual:@"move"] ? @"move" :
        [operation isEqual:@"create_archive"] ? @"read" : operation;
      if (!WQMCPAddRoot(path, recursive, NO, NO, action, roots, parents, error)) return nil;
    }
    if (transfer) args[@"source"] = path;
  }
  if ([@[@"create_file", @"write_file", @"patch_file"] containsObject:operation]) {
    data = WQMCPData(arguments, error);
    if (!data) return nil;
    args[@"data_base64"] = [data base64EncodedStringWithOptions:0];
    args[@"new_bytes"] = @(data.length);
  }
  if ([operation isEqual:@"patch_file"]) {
    struct stat st;
    id rawOffset = arguments[@"offset"];
    if (!WQAppsSupportIsInteger(rawOffset) || [rawOffset longLongValue] < 0 ||
        !wq_stat(path, &st) || !S_ISREG(st.st_mode) || (unsigned long long)[rawOffset unsignedLongLongValue] > (unsigned long long)st.st_size ||
        (unsigned long long)data.length > (unsigned long long)st.st_size - [rawOffset unsignedLongLongValue]) {
      WQMCPFail(error, @"patch_file requires a regular file and an in-range nonnegative byte offset."); return nil;
    }
    args[@"offset"] = rawOffset;
  }
  if ([operation isEqual:@"chmod"]) {
    id mode = arguments[@"mode"];
    if (!WQAppsSupportIsInteger(mode) || [mode longLongValue] < 0 || [mode longLongValue] > 0777) {
      WQMCPFail(error, @"chmod mode must be an integer from 0 through 511."); return nil;
    }
    args[@"mode"] = mode;
  }
  if ([operation isEqual:@"write_file"] || [operation isEqual:@"patch_file"]) {
    struct stat st;
    if (!wq_stat(path, &st) || !S_ISREG(st.st_mode)) { WQMCPFail(error, @"The selected file is missing or is not a regular file."); return nil; }
  }
  if ([operation isEqual:@"copy"] || [operation isEqual:@"move"] || [operation isEqual:@"create_archive"]) {
    NSString *destination = nil;
    if ([operation isEqual:@"move"]) {
      NSString *folder = WQMCPCleanPath(arguments[@"destination"]);
      struct stat st;
      if (!folder || !WQMCPOrdinaryPath(folder) || !wq_stat(folder, &st) || !S_ISDIR(st.st_mode) || WQMCPWithin(folder, path)) {
        WQMCPFail(error, @"move requires an existing destination folder outside the source tree."); return nil;
      }
      destination = [folder stringByAppendingPathComponent:path.lastPathComponent];
      args[@"destination"] = folder;
    } else {
      destination = WQMCPCleanPath(arguments[@"destination"]);
      args[@"destination"] = destination ?: @"";
    }
    if (!destination || WQMCPWithin(destination, path) || !WQMCPAbsent(destination, absent, parents, error)) return nil;
    if ([operation isEqual:@"create_archive"] && ![destination.pathExtension.lowercaseString isEqual:@"zip"]) {
      WQMCPFail(error, @"create_archive requires a .zip destination path."); return nil;
    }
  }
  if ([operation isEqual:@"rename"]) {
    NSString *inputDestination = WQMCPCleanPath(arguments[@"destination"]);
    NSString *name = [arguments[@"new_name"] isKindOfClass:NSString.class] ? arguments[@"new_name"] : inputDestination.lastPathComponent;
    if (!name.length || [name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
      WQMCPFail(error, @"rename requires a valid destination path or new_name."); return nil;
    }
    NSString *destination = WQMCPCleanPath([path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name]);
    if (!destination || [destination isEqual:path] || (inputDestination && ![inputDestination isEqual:destination]) ||
        !WQMCPAbsent(destination, absent, parents, error)) return nil;
    args[@"new_name"] = name;
    args[@"destination"] = destination;
  }
  if ([@[@"delete", @"delete_tree", @"chmod", @"write_file", @"patch_file", @"rename", @"copy", @"move", @"create_archive"] containsObject:operation] && !path) {
    WQMCPFail(error, @"A valid absolute path is required."); return nil;
  }
  args[@"operation"] = operation;
  args[@"roots"] = roots;
  args[@"absent"] = absent;
  args[@"parents"] = parents;
  args[@"containers"] = containers;
  NSArray *manifest = WQMCPManifest(args, operation, error);
  BOOL scope = forceScope;
  BOOL scopeComplete = YES;
  if (!manifest && !scope && WQMCPManifestLimitError(error ? *error : nil)) {
    if (error) *error = nil;
    scope = YES;
  }
  if (!manifest && !scope) return nil;
  unsigned long long bytes = 0;
  BOOL exactBytes = manifest != nil;
  if (manifest) {
    for (NSDictionary *item in manifest) {
      unsigned long long size = [item[@"bytes"] unsignedLongLongValue];
      if (ULLONG_MAX - bytes < size) { WQMCPFail(error, @"The manifest byte count overflowed."); return nil; }
      bytes += size;
    }
    if (!scope && (manifest.count > WQMCPFullManifestItemLimit || bytes > WQMCPFullManifestByteLimit)) scope = YES;
  }
  if (([operation isEqual:@"delete"] || [operation isEqual:@"delete_tree"]) && !scope && WQMCPHasSQLiteSet(manifest)) {
    WQMCPFail(error, @"SQLite databases with sidecars or companion files must be deleted together in the phone UI.");
    return nil;
  }
  NSMutableDictionary *summary = [NSMutableDictionary new];
  if (scope) {
    NSUInteger count = 0;
    NSArray *rootSummaries = WQMCPRootSummaries(args, manifest, &count, &bytes, &scopeComplete);
    manifest = @[];
    summary[@"approval_mode"] = @"scope";
    summary[@"scope_complete"] = @(scopeComplete);
    summary[@"item_limit"] = @(WQMCPFullManifestItemLimit);
    summary[@"byte_limit"] = @(WQMCPFullManifestByteLimit);
    summary[@"roots"] = rootSummaries;
    summary[@"item_count"] = @(count);
    summary[@"bytes"] = @(bytes);
  } else {
    summary[@"approval_mode"] = @"full";
    summary[@"roots"] = roots;
    summary[@"item_count"] = @(manifest.count);
    summary[@"bytes"] = @(bytes);
  }
  (void)exactBytes;
  summary[@"operation"] = operation;
  summary[@"destinations"] = absent;
  summary[@"contains_unrecoverable_deletion"] = @([operation isEqual:@"clean_app_caches"] || [operation isEqual:@"clean_all_caches"] || [operation isEqual:@"clear_app_data"] || [operation isEqual:@"clear_group_data"] || [operation isEqual:@"purge_backup"]);
  NSDictionary *request = [WQMCPStore() stageOperation:operation arguments:args manifest:manifest summary:summary error:error];
  if (!request && error && !*error) *error = @"The approval request could not be saved.";
  return request;
}

static BOOL WQMCPSameManifest(NSArray *expected, NSArray *actual, NSString **error)
{
  if (expected.count != actual.count) return WQMCPFail(error, @"The filesystem changed after preview. Request a fresh preview.");
  for (NSUInteger i = 0; i < expected.count; i++) {
    if (![expected[i] isEqual:actual[i]]) return WQMCPFail(error, @"The filesystem changed after preview. Request a fresh preview.");
  }
  return YES;
}

static NSDictionary *WQMCPExpectedItem(NSArray *manifest, NSString *path)
{
  for (NSDictionary *item in manifest) if ([item[@"path"] isEqual:path]) return item;
  return nil;
}

static BOOL WQMCPFresh(NSDictionary *args, NSArray *manifest, NSString **error)
{
  if (!WQMCPValidateParents(args[@"parents"] ?: @{}, error)) return NO;
  for (NSDictionary *container in args[@"containers"] ?: @[]) {
    NSDictionary *current = WQMCPContainer(container[@"container"], container[@"bundle_id"]);
    if (!current || ![current[@"identity"] isEqual:container[@"identity"]])
      return WQMCPFail(error, @"An approved app or App Group container changed after preview.");
    if (WQAppsSupportIsGroupID(container[@"bundle_id"]) &&
        ![wq_ls_group_folders()[container[@"container"]] isEqual:container[@"bundle_id"]])
      return WQMCPFail(error, @"The approved App Group path no longer maps to its identifier.");
  }
  NSArray *actual = WQMCPManifest(args, args[@"operation"] ?: @"", error);
  return actual && WQMCPSameManifest(manifest, actual, error);
}

static BOOL WQMCPVerifyScope(NSDictionary *args, NSString **error)
{
  if (!WQMCPValidateParents(args[@"parents"] ?: @{}, error)) return NO;
  for (NSDictionary *container in args[@"containers"] ?: @[]) {
    if (![container isKindOfClass:NSDictionary.class])
      return WQMCPFail(error, @"The approved container record is invalid.");
    NSDictionary *current = WQMCPContainer(container[@"container"], container[@"bundle_id"]);
    if (!current || ![current[@"identity"] isEqual:container[@"identity"]])
      return WQMCPFail(error, @"An approved app or App Group container changed after preview.");
    if (WQAppsSupportIsGroupID(container[@"bundle_id"]) &&
        ![wq_ls_group_folders()[container[@"container"]] isEqual:container[@"bundle_id"]])
      return WQMCPFail(error, @"The approved App Group path no longer maps to its identifier.");
  }
  for (NSDictionary *root in args[@"roots"] ?: @[]) {
    if (![root isKindOfClass:NSDictionary.class]) return WQMCPFail(error, @"The approved target record is invalid.");
    NSString *path = [root[@"path"] isKindOfClass:NSString.class] ? root[@"path"] : nil;
    struct stat st;
    if (!path || !wq_stat(path, &st) || ![root[@"identity"] isEqual:wq_identity_for_stat(&st)] ||
        [root[@"mode"] unsignedIntValue] != (st.st_mode & 07777) ||
        (root[@"version"] && ![root[@"version"] isEqual:WQMCPSnapshot(&st)]))
      return WQMCPFail(error, [@"An approved target changed after preview: " stringByAppendingString:path ?: @"(invalid)"]);
  }
  for (id candidate in args[@"absent"] ?: @[]) {
    if (![candidate isKindOfClass:NSString.class]) return WQMCPFail(error, @"The approved destination record is invalid.");
    struct stat st;
    if (wq_stat(candidate, &st) || errno != ENOENT)
      return WQMCPFail(error, [@"An approved destination changed after preview: " stringByAppendingString:candidate]);
  }
  return YES;
}

static BOOL WQMCPPathMatches(NSString *path, NSDictionary *item, NSString **error)
{
  struct stat st;
  if (!item || !wq_stat(path, &st) || !WQMCPMatches(item, &st, YES))
    return WQMCPFail(error, [@"The approved item changed before execution: " stringByAppendingString:path ?: @"(invalid)"]);
  return YES;
}

static BOOL WQMCPCheckCacheContainer(NSDictionary *container, NSString **error)
{
  NSString *path = container[@"container"], *identifier = container[@"bundle_id"];
  struct stat st;
  if (!path || !wq_deleting_allowed() || !WQMCPWriteAccessEnabled() || !WQMCPReadAccessEnabled() ||
      !wq_grant(path) || !wq_stat(path, &st) || !S_ISDIR(st.st_mode) ||
      ![container[@"identity"] isEqual:wq_identity_for_stat(&st)] || ![wq_container_label(path) isEqual:identifier])
    return WQMCPFail(error, @"The cache container or permissions changed after approval.");
  return YES;
}

static int WQMCPOpenDirectory(NSString *path, int parentFD, NSString *name, NSDictionary *expected, NSString **error)
{
  int fd = openat(parentFD, name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0 && (errno == EACCES || errno == EPERM) && wq_grant(path))
    fd = openat(parentFD, name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  struct stat st;
  if (fd < 0 || fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) ||
      ![expected[@"identity"] isEqual:wq_identity_for_stat(&st)] || [expected[@"mode"] unsignedIntValue] != (st.st_mode & 07777)) {
    int saved = errno;
    if (fd >= 0) close(fd);
    errno = saved;
    WQMCPFail(error, [@"An approved directory changed or could not be opened: " stringByAppendingString:path]);
    return -1;
  }
  return fd;
}

static int WQMCPOpenPinnedParent(NSString *rawPath, NSDictionary *parents, NSString **error)
{
  NSString *path = WQCanonicalVarPath(rawPath);
  if (![path hasPrefix:@"/"] || ![parents isKindOfClass:NSDictionary.class]) {
    WQMCPFail(error, @"The approved parent chain is missing or invalid.");
    return -1;
  }
  int current = open("/", O_SEARCH | O_CLOEXEC);
  struct stat st;
  NSDictionary *root = parents[@"/"];
  if (current < 0 || fstat(current, &st) != 0 || ![root[@"identity"] isEqual:wq_identity_for_stat(&st)]) {
    if (current >= 0) close(current);
    WQMCPFail(error, @"The filesystem root changed after preview.");
    return -1;
  }
  NSString *currentPath = @"/";
  for (NSString *part in [path componentsSeparatedByString:@"/"]) {
    if (!part.length) continue;
    if ([part isEqual:@"."] || [part isEqual:@".."] || [part containsString:@"/"]) {
      close(current);
      WQMCPFail(error, @"The approved parent path contains an invalid component.");
      return -1;
    }
    NSString *nextPath = [currentPath isEqual:@"/"] ? [currentPath stringByAppendingString:part] : [currentPath stringByAppendingPathComponent:part];
    NSDictionary *expected = parents[nextPath];
    if (![expected isKindOfClass:NSDictionary.class]) {
      close(current);
      WQMCPFail(error, @"An approved parent identity is missing.");
      return -1;
    }
    int next = openat(current, part.fileSystemRepresentation, O_SEARCH | O_NOFOLLOW | O_CLOEXEC);
    if (next < 0 && (errno == EACCES || errno == EPERM) && wq_grant(nextPath))
      next = openat(current, part.fileSystemRepresentation, O_SEARCH | O_NOFOLLOW | O_CLOEXEC);
    int saved = errno;
    if (next < 0 || fstat(next, &st) != 0 || !S_ISDIR(st.st_mode) ||
        ![expected[@"identity"] isEqual:wq_identity_for_stat(&st)]) {
      if (next >= 0) close(next);
      close(current);
      errno = saved;
      WQMCPFail(error, @"An approved parent changed or could not be opened without following links.");
      return -1;
    }
    close(current);
    current = next;
    currentPath = nextPath;
  }
  return current;
}

static BOOL WQMCPRootStillNamed(int parentFD, NSString *rootPath, NSDictionary *rootItem,
    NSDictionary *parents, NSString **error)
{
  NSString *parentPath = rootPath.stringByDeletingLastPathComponent;
  struct stat parentStat, rootStat;
  if (!WQMCPValidateParents(parents, error) || fstat(parentFD, &parentStat) != 0 ||
      ![parents[parentPath][@"identity"] isEqual:wq_identity_for_stat(&parentStat)] ||
      fstatat(parentFD, rootPath.lastPathComponent.fileSystemRepresentation, &rootStat, AT_SYMLINK_NOFOLLOW) != 0 ||
      !WQMCPMatches(rootItem, &rootStat, NO) ||
      (rootItem[@"mode"] && [rootItem[@"mode"] unsignedIntValue] != (uint32_t)(rootStat.st_mode & 07777)))
    return WQMCPFail(error, @"The approved deletion path or root changed during execution.");
  return YES;
}

static BOOL WQMCPExactDeleteFile(NSString *path, NSDictionary *item, NSDictionary *container,
    NSDictionary *parents, NSString **error)
{
  if (container && !WQMCPCheckCacheContainer(container, error)) return NO;
  if (!wq_deleting_allowed() || !WQMCPReadAccessEnabled() || !WQMCPWriteAccessEnabled())
    return WQMCPFail(error, @"Delete permission was turned off after approval.");
  if (container) {
    NSString *containerPath = container[@"container"];
    if (!WQMCPWithin(path, containerPath) || !WQCacheSafetyTargetMatchesContainer(path, containerPath,
        [path substringFromIndex:containerPath.length + 1]))
      return WQMCPFail(error, @"The approved cache target is no longer inside its verified app container.");
  }
  NSString *parentPath = path.stringByDeletingLastPathComponent;
  int parent = WQMCPOpenPinnedParent(parentPath, parents, error);
  if (parent < 0) return NO;
  struct stat st;
  BOOL ok = WQMCPValidateParents(parents, error) &&
    fstatat(parent, path.lastPathComponent.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0 &&
    WQMCPMatches(item, &st, YES);
  if (ok) ok = unlinkat(parent, path.lastPathComponent.fileSystemRepresentation, 0) == 0;
  close(parent);
  if (!ok) return WQMCPFail(error, @"The approved file changed or could not be removed; no other file was touched.");
  return YES;
}

static BOOL WQMCPPreservedRootMatchesManifest(int rootFD, NSString *rootPath, NSArray *manifest)
{
  NSMutableSet<NSString *> *expected = [NSMutableSet new];
  for (NSDictionary *item in manifest) {
    NSString *path = item[@"path"];
    if (![item[@"action"] isEqual:@"preserve_metadata"] || !item[@"identity"] || !WQMCPWithin(path, rootPath) || [path isEqual:rootPath]) continue;
    NSString *relative = [path substringFromIndex:rootPath.length + 1];
    if (relative.length && ![relative containsString:@"/"]) [expected addObject:relative];
  }
  int listing = fcntl(rootFD, F_DUPFD_CLOEXEC, 0);
  if (listing < 0) return NO;
  DIR *directory = fdopendir(listing);
  if (!directory) { close(listing); return NO; }
  NSMutableSet<NSString *> *actual = [NSMutableSet new];
  BOOL valid = YES;
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(directory);
    if (!entry) { valid = errno == 0; break; }
    if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
    NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
    if (!name) { valid = NO; break; }
    [actual addObject:name];
  }
  closedir(directory);
  return valid && [actual isEqualToSet:expected];
}

static BOOL WQMCPExactDeleteTree(NSString *rootPath, NSArray *manifest, NSDictionary *container,
    NSDictionary *parents, BOOL backupStorage, BOOL preserveRoot, unsigned long long *freed, NSString **error)
{
  if (container && !WQMCPCheckCacheContainer(container, error)) return NO;
  if (!wq_deleting_allowed() || !WQMCPReadAccessEnabled() || !WQMCPWriteAccessEnabled())
    return WQMCPFail(error, @"Delete permission was turned off after approval.");
  NSDictionary *rootItem = WQMCPExpectedItem(manifest, rootPath);
  if ([rootItem[@"type"] isEqual:@"file"]) {
    if (!container && !backupStorage) return WQMCPFail(error, @"Ordinary files must be deleted through WQ Files so their original backup is retained.");
    BOOL ok = WQMCPExactDeleteFile(rootPath, rootItem, container, parents, error);
    if (ok && freed) *freed += [rootItem[@"bytes"] unsignedLongLongValue];
    return ok;
  }
  if (![rootItem[@"type"] isEqual:@"directory"])
    return WQMCPFail(error, @"The approved deletion root is no longer a directory.");
  if (container) {
    NSString *containerPath = container[@"container"];
    if (!WQMCPWithin(rootPath, containerPath) || !WQCacheSafetyTargetMatchesContainer(rootPath, containerPath,
        [rootPath substringFromIndex:containerPath.length + 1]))
      return WQMCPFail(error, @"The approved deletion root is no longer inside its verified app container.");
  }
  NSString *parentPath = rootPath.stringByDeletingLastPathComponent;
  int parent = WQMCPOpenPinnedParent(parentPath, parents, error);
  if (parent < 0) return NO;
  int root = WQMCPOpenDirectory(rootPath, parent, rootPath.lastPathComponent, rootItem, error);
  if (root < 0) { close(parent); return NO; }
  struct stat named;
  if (fstat(root, &named) != 0 || !WQMCPMatches(rootItem, &named, YES) ||
      !WQMCPRootStillNamed(parent, rootPath, rootItem, parents, error)) {
    close(root); close(parent); return WQMCPFail(error, @"The approved deletion root moved after preview.");
  }
  NSMutableArray *directories = [NSMutableArray new], *leaves = [NSMutableArray new];
  for (NSDictionary *item in manifest) {
    NSString *path = item[@"path"];
    if (![path isEqual:rootPath] && !WQMCPWithin(path, rootPath)) continue;
    if ([item[@"action"] isEqual:@"preserve_metadata"]) continue;
    if ([item[@"type"] isEqual:@"directory"] && ![path isEqual:rootPath]) [directories addObject:item];
    else if (![path isEqual:rootPath]) [leaves addObject:item];
  }
  [leaves sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"path"] compare:b[@"path"]]; }];
  [directories sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    NSUInteger ad = [a[@"path"] pathComponents].count, bd = [b[@"path"] pathComponents].count;
    return ad > bd ? NSOrderedAscending : ad < bd ? NSOrderedDescending : [a[@"path"] compare:b[@"path"]];
  }];
  BOOL ok = YES;
  for (NSDictionary *item in leaves) {
    if (!wq_deleting_allowed() || !WQMCPWriteAccessEnabled() || !WQMCPReadAccessEnabled()) { ok = NO; WQMCPFail(error, @"Delete permission was turned off after approval."); break; }
    NSString *path = item[@"path"], *relative = [path substringFromIndex:rootPath.length + 1];
    NSArray *parts = [relative componentsSeparatedByString:@"/"];
    int current = dup(root);
    NSString *walk = rootPath;
    for (NSUInteger i = 0; i + 1 < parts.count && current >= 0; i++) {
      walk = [walk stringByAppendingPathComponent:parts[i]];
      NSDictionary *directoryItem = WQMCPExpectedItem(manifest, walk);
      int next = WQMCPOpenDirectory(walk, current, parts[i], directoryItem, error);
      close(current); current = next;
    }
    if (current < 0) { ok = NO; break; }
    NSString *leaf = parts.lastObject;
    struct stat st;
    if (!WQMCPRootStillNamed(parent, rootPath, rootItem, parents, error) ||
        fstatat(current, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0 || !WQMCPMatches(item, &st, YES)) {
      close(current); ok = NO; WQMCPFail(error, [@"An approved item changed before removal: " stringByAppendingString:path]); break;
    }
    if (!backupStorage && !container && [item[@"type"] isEqual:@"file"]) {
      close(current);
      ok = NO;
      WQMCPFail(error, @"Ordinary files must be deleted through WQFiles so their original backup is retained.");
      break;
    }
    if (unlinkat(current, leaf.fileSystemRepresentation, 0) != 0) {
      close(current); ok = NO; WQMCPFail(error, [@"Could not remove the approved item (new items are never removed): " stringByAppendingString:path]); break;
    }
    if (freed && [item[@"type"] isEqual:@"file"]) *freed += [item[@"bytes"] unsignedLongLongValue];
    close(current);
  }
  for (NSDictionary *item in directories) {
    if (!ok) break;
    if (!wq_deleting_allowed() || !WQMCPWriteAccessEnabled() || !WQMCPReadAccessEnabled()) { ok = NO; WQMCPFail(error, @"Delete permission was turned off after approval."); break; }
    NSString *path = item[@"path"], *relative = [path substringFromIndex:rootPath.length + 1];
    NSArray *parts = [relative componentsSeparatedByString:@"/"];
    int current = dup(root);
    NSString *walk = rootPath;
    for (NSUInteger i = 0; i + 1 < parts.count && current >= 0; i++) {
      walk = [walk stringByAppendingPathComponent:parts[i]];
      int next = WQMCPOpenDirectory(walk, current, parts[i], WQMCPExpectedItem(manifest, walk), error);
      close(current); current = next;
    }
    if (current < 0) { ok = NO; break; }
    NSString *leaf = parts.lastObject;
    struct stat st;
    if (!WQMCPRootStillNamed(parent, rootPath, rootItem, parents, error) ||
        fstatat(current, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0 || !WQMCPMatches(item, &st, YES) ||
        unlinkat(current, leaf.fileSystemRepresentation, AT_REMOVEDIR) != 0) {
      close(current); ok = NO; WQMCPFail(error, [@"A directory changed or gained an unapproved child; it was left in place: " stringByAppendingString:path]); break;
    }
    close(current);
  }
  if (ok) {
    struct stat now;
    if (!WQMCPRootStillNamed(parent, rootPath, rootItem, parents, error) ||
        fstatat(parent, rootPath.lastPathComponent.fileSystemRepresentation, &now, AT_SYMLINK_NOFOLLOW) != 0 ||
        ![rootItem[@"identity"] isEqual:wq_identity_for_stat(&now)] || (now.st_mode & 07777) != [rootItem[@"mode"] unsignedIntValue] ||
        (preserveRoot && !WQMCPPreservedRootMatchesManifest(root, rootPath, manifest)) ||
        (!preserveRoot && unlinkat(parent, rootPath.lastPathComponent.fileSystemRepresentation, AT_REMOVEDIR) != 0)) {
      ok = NO;
      WQMCPFail(error, preserveRoot ? @"The approved cache directory changed during cleanup." : @"The deletion root gained an unapproved item and was left in place.");
    }
  }
  close(root); close(parent);
  return ok;
}

static BOOL WQMCPHasSQLiteSet(NSArray *manifest)
{
  NSMutableSet *paths = [NSMutableSet new];
  for (NSDictionary *item in manifest) if ([item[@"type"] isEqual:@"file"]) [paths addObject:item[@"path"]];
  for (NSString *path in paths) {
    NSString *name = path.lastPathComponent;
    if (wq_sqlite_is_companion(name)) return YES;
    for (NSString *suffix in @[@"-wal", @"-shm", @"-journal"])
      if ([paths containsObject:[[path stringByAppendingString:suffix] copy]]) return YES;
  }
  return NO;
}

static BOOL WQMCPDeleteOrdinary(NSString *root, NSArray *manifest, NSUInteger *changed, NSString **error)
{
  NSMutableArray *items = [NSMutableArray new];
  for (NSDictionary *item in manifest) {
    NSString *path = item[@"path"];
    if ([item[@"action"] isEqual:@"delete"] && ([path isEqual:root] || WQMCPWithin(path, root))) [items addObject:item];
  }
  [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    NSUInteger ad = [a[@"path"] pathComponents].count, bd = [b[@"path"] pathComponents].count;
    return ad > bd ? NSOrderedAscending : ad < bd ? NSOrderedDescending : [a[@"path"] compare:b[@"path"]];
  }];
  for (NSDictionary *item in items) {
    NSString *path = item[@"path"];
    if (!wq_deleting_allowed() || !WQMCPReadAccessEnabled() || !WQMCPWriteAccessEnabled())
      return WQMCPFail(error, @"Delete permission was turned off after approval.");
    struct stat st;
    if (!wq_stat(path, &st) || ![item[@"identity"] isEqual:wq_identity_for_stat(&st)] ||
        [item[@"mode"] unsignedIntValue] != (st.st_mode & 07777) ||
        ([item[@"type"] isEqual:@"file"] && ![item[@"version"] isEqual:WQMCPSnapshot(&st)]))
      return WQMCPFail(error, [@"An approved item changed before deletion; the rest was left alone: " stringByAppendingString:path]);
    BOOL ok = NO;
    NSString *itemError = nil;
    if ([item[@"type"] isEqual:@"file"]) {
      NSDictionary *apiVersion = [item[@"api_version"] isKindOfClass:NSDictionary.class] ? item[@"api_version"] : nil;
      if (!apiVersion) return WQMCPFail(error, @"The approved file version is unavailable; request a new preview.");
      ok = wq_delete_expecting_version(path, item[@"identity"], apiVersion, &itemError);
    } else {
      ok = wq_delete_expecting(path, item[@"identity"], &itemError);
    }
    if (!ok) return WQMCPFail(error, [NSString stringWithFormat:@"Could not delete %@; already-deleted files remain in the original backup unit. %@", path, itemError ?: @"The original API refused the change."]);
    if (changed) (*changed)++;
  }
  return YES;
}

static BOOL WQMCPCreateArchive(NSDictionary *args, NSArray *manifest, BOOL scopeMode, NSString **error)
{
  NSString *source = args[@"source"], *destination = args[@"destination"];
  WQArchiveIO *io = [WQArchiveIO new];
  io.stat = ^BOOL(NSString *path, struct stat *st) { return wq_stat(path, st); };
  io.list = ^NSArray<NSString *> *(NSString *path) { return wq_list(path, NULL); };
  io.openRead = ^int(NSString *path) { return wq_open_for_reading(path); };
  io.skipUnreadable = YES;
  io.expectedUnreadableNames = [NSSet setWithObject:kWQContainerMetadataName];
  NSString *temporary = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"zip"]];
  NSString *archiveError = nil;
  NSUInteger skipped = 0;
  BOOL created = (scopeMode ? WQMCPVerifyScope(args, error) : WQMCPFresh(args, manifest, error)) &&
    wq_zip_write(@[source], temporary, io, nil, nil, &skipped, &archiveError);
  BOOL stillFresh = created && skipped == 0 && (scopeMode || WQMCPFresh(args, manifest, error));
  if (!created || !stillFresh) { if (error && !*error) *error = archiveError ?: @"The source changed while the ZIP was being created."; unlink(temporary.fileSystemRepresentation); return NO; }
  BOOL ok = io.unreadable == 0 && skipped == 0;
  if (!ok) {
    if (error) *error = archiveError ?: @"The archive skipped unreadable source items.";
    unlink(temporary.fileSystemRepresentation);
    return NO;
  }
  BOOL published = wq_create_file_from(destination, temporary, &archiveError);
  unlink(temporary.fileSystemRepresentation);
  if (!published) {
    if (error) *error = archiveError ?: @"The archive could not be published at the approved destination.";
    return NO;
  }
  return YES;
}

static BOOL WQMCPExtractArchive(NSDictionary *args, NSArray *manifest, BOOL scopeMode, NSString **error)
{
  NSString *zipPath = args[@"path"], *destination = args[@"destination"];
  NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"WQMCP-extract-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  if (![NSFileManager.defaultManager createDirectoryAtPath:work withIntermediateDirectories:NO attributes:nil error:nil])
    return WQMCPFail(error, @"Cannot create a temporary extraction folder.");
  NSString *local = [work stringByAppendingPathComponent:@"out"];
  if (![NSFileManager.defaultManager createDirectoryAtPath:local withIntermediateDirectories:NO attributes:nil error:nil]) {
    [NSFileManager.defaultManager removeItemAtPath:work error:nil];
    return WQMCPFail(error, @"Cannot prepare the temporary extraction folder.");
  }
  struct statfs fs;
  unsigned long long available = statfs(work.fileSystemRepresentation, &fs) == 0 ? (unsigned long long)fs.f_bavail * fs.f_bsize : 0;
  unsigned long long reserve = 256ull * 1024 * 1024;
  unsigned long long limit = available > reserve ? (available - reserve) / 2 : 0;
  WQArchiveIO *io = [WQArchiveIO new];
  io.stat = ^BOOL(NSString *path, struct stat *st) { return wq_stat(path, st); };
  io.list = ^NSArray<NSString *> *(NSString *path) { return wq_list(path, NULL); };
  io.openRead = ^int(NSString *path) { return wq_open_for_reading(path); };
  NSUInteger files = 0, skipped = 0;
  NSString *archiveError = nil;
  BOOL ok = wq_zip_extract(zipPath, local, io, limit, nil, nil, &files, &skipped, &archiveError);
  if (ok && skipped) { ok = NO; archiveError = @"The ZIP contains symbolic links that MCP extraction cannot safely create."; }
  if (ok) ok = scopeMode ? WQMCPVerifyScope(args, error) : WQMCPFresh(args, manifest, error);
  if (ok) {
    archiveError = nil;
    ok = wq_copy_tree_new(local, destination, nil, &archiveError);
  }
  [NSFileManager.defaultManager removeItemAtPath:work error:nil];
  (void)files;
  if (!ok) WQMCPFail(error, archiveError ?: @"The archive could not be extracted.");
  return ok;
}

static NSDictionary *WQMCPRun(NSDictionary *request, NSString **error)
{
  NSString *operation = request[@"operation"];
  NSDictionary *args = request[@"arguments"];
  NSArray *manifest = request[@"manifest"];
  if (![operation isKindOfClass:NSString.class] || ![args isKindOfClass:NSDictionary.class] ||
      ![manifest isKindOfClass:NSArray.class] || ![args[@"operation"] isEqual:operation]) {
    WQMCPFail(error, @"The approved request is malformed."); return nil;
  }
  if (!WQMCPPermissions(operation, error)) return nil;
  BOOL scopeMode = [request[@"summary"][@"approval_mode"] isEqual:@"scope"];
  if (!(scopeMode ? WQMCPVerifyScope(args, error) : WQMCPFresh(args, manifest, error))) return nil;
  NSDictionary *rootItem = nil;
  NSDictionary *rootSnapshot = nil;
  NSString *path = args[@"path"];
  for (NSDictionary *item in manifest) if ([item[@"path"] isEqual:path]) { rootItem = item; break; }
  for (NSDictionary *root in args[@"roots"] ?: @[]) if ([root[@"path"] isEqual:path]) { rootSnapshot = root; break; }
  NSDictionary *rootIdentity = rootItem[@"identity"] ?: rootSnapshot[@"identity"];
  NSString *fileError = nil;
  NSUInteger changed = 0;
  unsigned long long freed = 0;
  BOOL ok = NO;
  if ([operation isEqual:@"create_file"]) ok = wq_create_file(path, [[NSData alloc] initWithBase64EncodedString:args[@"data_base64"] options:0], &fileError);
  else if ([operation isEqual:@"create_folder"]) ok = wq_create_dir(path, &fileError);
  else if ([operation isEqual:@"write_file"]) {
    if (![rootItem[@"api_version"] isKindOfClass:NSDictionary.class]) { WQMCPFail(error, @"The original file version cannot be verified safely."); return nil; }
    NSData *data = [[NSData alloc] initWithBase64EncodedString:args[@"data_base64"] options:0];
    ok = data && wq_write_if_unchanged(path, data, rootItem[@"api_version"], &fileError);
  } else if ([operation isEqual:@"patch_file"]) {
    if (![rootItem[@"api_version"] isKindOfClass:NSDictionary.class]) { WQMCPFail(error, @"The original file version cannot be verified safely."); return nil; }
    NSData *data = [[NSData alloc] initWithBase64EncodedString:args[@"data_base64"] options:0];
    NSDictionary *runs = data ? @{@([args[@"offset"] unsignedLongLongValue]): data} : nil;
    ok = runs && wq_patch_if_unchanged(path, runs, rootItem[@"api_version"], &fileError);
  } else if ([operation isEqual:@"copy"]) {
    NSString *source = args[@"source"], *destination = args[@"destination"];
    struct stat sourceStat;
    BOOL sourceDirectory = wq_stat(source, &sourceStat) && S_ISDIR(sourceStat.st_mode);
    if (sourceDirectory) {
      ok = wq_copy_tree_new(source, destination, nil, &fileError);
    } else {
      NSString *temporary = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
      ok = wq_copy_to_local(source, temporary, &fileError) && (scopeMode || WQMCPFresh(args, manifest, error)) && wq_create_file_from(destination, temporary, &fileError);
      unlink(temporary.fileSystemRepresentation);
    }
  } else if ([operation isEqual:@"move"]) {
    struct stat sourceStat;
    if (wq_stat(args[@"source"], &sourceStat) && S_ISDIR(sourceStat.st_mode)) {
      NSUInteger failed = wq_move_batch(@[args[@"source"]], @[rootIdentity ?: @{}], args[@"destination"], &fileError);
      ok = failed == 0;
    } else {
      ok = wq_move_expecting(args[@"source"], args[@"destination"], rootIdentity, &fileError);
    }
  } else if ([operation isEqual:@"rename"]) {
    ok = wq_rename_expecting(path, args[@"new_name"], rootIdentity, &fileError);
  } else if ([operation isEqual:@"chmod"]) {
    if (!WQMCPPathMatches(path, rootItem, error)) return nil;
    ok = wq_chmod_expecting(path, (mode_t)[args[@"mode"] unsignedIntValue], rootItem[@"identity"], &fileError);
  } else if ([operation isEqual:@"delete"] || [operation isEqual:@"delete_tree"]) {
    if (!scopeMode && WQMCPHasSQLiteSet(manifest)) { WQMCPFail(error, @"Delete a SQLite database and its sidecars in the phone UI as one operation."); return nil; }
    if (scopeMode) {
      NSUInteger deleted = 0;
      ok = [rootItem[@"type"] isEqual:@"file"] ?
        WQMCPDeleteOrdinary(path, @[rootItem], &changed, &fileError) :
        wq_delete_tree_expecting(path, rootIdentity, nil, nil, &deleted, NULL, &fileError);
      if (ok && deleted) changed = deleted;
    } else {
      ok = WQMCPDeleteOrdinary(path, manifest, &changed, &fileError);
    }
  } else if ([operation isEqual:@"clean_app_caches"] || [operation isEqual:@"clean_all_caches"] || [operation isEqual:@"purge_backup"]) {
    if ([operation isEqual:@"purge_backup"] && !wq_backup_unit_deletable(path)) { WQMCPFail(error, @"The selected backup unit is no longer removable."); return nil; }
    ok = YES;
    for (NSDictionary *root in args[@"roots"]) {
      if (![root[@"action"] isEqual:@"delete"]) continue;
      if (scopeMode) {
        struct stat st;
        NSString *rootPath = root[@"path"];
        if (!wq_stat(rootPath, &st) || ![root[@"identity"] isEqual:wq_identity_for_stat(&st)] ||
            [root[@"mode"] unsignedIntValue] != (st.st_mode & 07777)) {
          ok = NO; fileError = @"An approved target changed after preview."; break;
        }
        if ([operation isEqual:@"purge_backup"]) {
          if (!wq_delete_backup(rootPath, &fileError)) { ok = NO; break; }
        } else if (S_ISDIR(st.st_mode)) {
          unsigned long long partFreed = 0;
          if (!wq_purge_contents_expecting(rootPath, st.st_dev, st.st_ino, &partFreed, nil)) {
            ok = NO; fileError = @"The approved scope cleanup could not be completed safely."; break;
          }
          freed += partFreed;
        } else if (S_ISREG(st.st_mode) && [root[@"api_version"] isKindOfClass:NSDictionary.class]) {
          if (!wq_delete_expecting_version(rootPath, root[@"identity"], root[@"api_version"], &fileError)) { ok = NO; break; }
          freed += (unsigned long long)st.st_size;
        } else {
          ok = NO; fileError = @"An approved cache target has an unexpected type."; break;
        }
      } else {
        NSDictionary *container = root[@"container"];
        if (!WQMCPExactDeleteTree(root[@"path"], manifest, container, args[@"parents"],
            [operation isEqual:@"purge_backup"], [root[@"preserve_root"] boolValue], &freed, &fileError)) { ok = NO; break; }
      }
      changed++;
    }
  } else if ([operation isEqual:@"clear_app_data"] || [operation isEqual:@"clear_group_data"]) {
    if (scopeMode) {
      NSDictionary *result = wq_mcp_execute_app_operation(operation, args, &fileError);
      if (result) return result;
    } else {
      NSDictionary *container = [operation isEqual:@"clear_group_data"] ? nil : [args[@"containers"] firstObject];
      ok = YES;
      for (NSDictionary *root in args[@"roots"]) {
        if (![root[@"action"] isEqual:@"delete"]) continue;
        if (!WQMCPExactDeleteTree(root[@"path"], manifest, container, args[@"parents"], NO,
            [root[@"preserve_root"] boolValue], &freed, &fileError)) { ok = NO; break; }
        changed++;
      }
      if (ok) return @{ @"ok": @YES, @"operation": operation, @"path": args[@"container"],
        @"bytes": @(freed), @"items_changed": @(changed) };
    }
  } else if ([@[@"backup_app", @"backup_group", @"restore_app_backup", @"restore_recently_deleted"] containsObject:operation]) {
    NSDictionary *result = wq_mcp_execute_app_operation(operation, args, &fileError);
    if (result) return result;
  } else if ([operation isEqual:@"create_archive"]) {
    ok = WQMCPCreateArchive(args, manifest, scopeMode, &fileError);
  } else if ([operation isEqual:@"extract_archive"]) {
    ok = WQMCPExtractArchive(args, manifest, scopeMode, &fileError);
  } else {
    WQMCPFail(error, @"Unsupported approved operation."); return nil;
  }
  if (!ok) {
    WQMCPFail(error, fileError ?: @"The approved operation did not complete.");
    return nil;
  }
  return @{ @"ok": @YES, @"operation": operation, @"path": path ?: @"", @"bytes": @(freed), @"items_changed": @(changed) };
}

NSDictionary<NSString *, id> *WQMCPExecuteApprovedRequest(NSDictionary<NSString *, id> *request, NSString **errorText)
{
  if (errorText) *errorText = nil;
  id requestID = [request isKindOfClass:NSDictionary.class] ? (request[@"id"] ?: request[@"request_id"]) : nil;
  if (![requestID isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:requestID]) {
    WQMCPFail(errorText, @"A request ID from the on-device approval queue is required."); return nil;
  }
  WQMCPApprovalStore *store = WQMCPStore();
  NSDictionary *stored = [store requestWithID:requestID];
  BOOL alreadyClaimed = [stored[@"status"] isEqual:@"running"] && [request[@"status"] isEqual:@"running"];
  BOOL approved = [stored[@"status"] isEqual:@"approved"];
  if (!approved && !alreadyClaimed) {
    WQMCPFail(errorText, @"This request has not been approved on the phone, has expired, or has already been used."); return nil;
  }
  if (![stored[@"expiresAt"] isKindOfClass:NSNumber.class] || [stored[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970) {
    WQMCPFail(errorText, @"The preview expired. Request a fresh preview."); return nil;
  }
  NSString *permissionError = nil;
  if (!WQMCPPermissions(stored[@"operation"], &permissionError)) { WQMCPFail(errorText, permissionError); return nil; }
  NSDictionary *claimed = alreadyClaimed ? stored : [store claimApprovedRequest:requestID];
  if (![claimed[@"status"] isEqual:@"running"]) {
    WQMCPFail(errorText, @"The approved request expired or another execution already claimed it."); return nil;
  }
  NSDictionary *result = nil;
  NSString *executionError = nil;
  @try {
    if ([claimed[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970)
      WQMCPFail(&executionError, @"The preview expired before execution began.");
    else result = WQMCPRun(claimed, &executionError);
  } @catch (NSException *exception) {
    executionError = [NSString stringWithFormat:@"Execution stopped safely: %@", exception.reason ?: @"unexpected error"];
  }
  BOOL success = result != nil;
  NSDictionary *storedResult = result ?: @{ @"ok": @NO, @"error": executionError ?: @"The approved operation failed." };
  [store finishRequest:requestID result:storedResult success:success];
  if (!success) { WQMCPFail(errorText, executionError ?: @"The approved operation failed."); return nil; }
  return result;
}
