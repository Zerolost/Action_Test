#import "WQMCPUI.h"
#import "WQMCPApprovalStore.h"
#import "WQMCPChanges.h"
#import "WQMCPServer.h"
#import "WQMCPTools.h"
#import "WQAccess.h"
#import "WQUI.h"
#import <UserNotifications/UserNotifications.h>

static NSString *const WQMCPAllowLANPreference = @"WQMCPAllowLAN";
static NSNotificationName const WQMCPRequestsChangedNotification = @"WQMCPRequestsChangedNotification";

static NSString *WQMCPHumanOperation(NSString *operation)
{
    NSDictionary *names = @{@"create_file": @"Create file", @"create_folder": @"Create folder", @"write_file": @"Edit file",
        @"patch_file": @"Patch file", @"copy": @"Copy", @"move": @"Move", @"rename": @"Rename", @"delete": @"Delete",
        @"delete_tree": @"Delete folder tree", @"chmod": @"Change permissions", @"clean_app_caches": @"Clean app caches",
        @"clean_all_caches": @"Clean all app caches", @"clear_app_data": @"Clear app data",
        @"purge_backup": @"Delete backup permanently",
        @"restore_recently_deleted": @"Restore recently deleted file", @"create_archive": @"Create ZIP archive"};
    return names[operation] ?: operation;
}

static NSString *WQMCPSize(unsigned long long bytes)
{
    NSByteCountFormatter *formatter = [NSByteCountFormatter new];
    formatter.countStyle = NSByteCountFormatterCountStyleFile;
    formatter.includesUnit = YES;
    return [formatter stringFromByteCount:(long long)MIN(bytes, (unsigned long long)LLONG_MAX)];
}

static void WQMCPAlert(UIViewController *host, NSString *title, NSString *message)
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:alert animated:YES completion:nil];
}

@interface WQMCPSettingsViewController : UITableViewController
@end

@interface WQMCPPendingViewController : UITableViewController
@end

@interface WQMCPReviewViewController : UITableViewController
- (instancetype)initWithRequestID:(NSString *)requestID;
@end

@implementation WQMCPSettingsViewController

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = @"MCP Server";
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    WQMCPConfigureServer();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:WQMCPRequestsChangedNotification object:nil];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Done" style:UIBarButtonItemStylePlain target:self action:@selector(done)];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)done
{
    if (self.navigationController.viewControllers.firstObject == self)
        [self dismissViewControllerAnimated:YES completion:nil];
    else
        [self.navigationController popViewControllerAnimated:YES];
}

- (void)reload
{
    [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reload];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return section == 0 ? 4 : section == 1 ? 4 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return section == 0 ? @"Service" : section == 1 ? @"Permissions" : @"Approvals";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 0) return @"MCP uses HTTP. Localhost is for this iPhone. Wi-Fi access sends the bearer token and file data in cleartext; enable it only on a trusted network. iOS may suspend background apps: short in-flight work gets a background-time request, but a permanent listener cannot be guaranteed.";
    if (section == 1) return @"Read and change access start off. Every file change requires you to review the complete manifest in WQFiles. MCP cannot approve its own requests. Cache clearing and app-data clearing do not keep a backup; ordinary file deletion follows WQFiles’ backup policy.";
    return @"Requests received while the app is backgrounded remain pending. Return to this screen to review and approve or reject them.";
}

- (UITableViewCell *)cellForToggle:(NSIndexPath *)indexPath title:(NSString *)title symbol:(NSString *)symbol value:(BOOL)value action:(void (^)(BOOL))action
{
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"wq-mcp-setting"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"wq-mcp-setting"];
    UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
    content.text = title;
    content.image = [UIImage systemImageNamed:symbol];
    cell.contentConfiguration = content;
    UISwitch *toggle = [UISwitch new];
    toggle.on = value;
    [toggle addAction:[UIAction actionWithHandler:^(UIAction *item) { action(((UISwitch *)item.sender).isOn); }]
      forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)startServer:(BOOL)enabled
{
    WQMCPServer *server = WQMCPSharedServer();
    if (!enabled) {
        [server stop];
        [self reload];
        return;
    }
    NSString *error = nil;
    BOOL allowLAN = [NSUserDefaults.standardUserDefaults boolForKey:WQMCPAllowLANPreference];
    if (![server startAllowingLAN:allowLAN error:&error]) {
        WQMCPAlert(self, @"MCP server could not start", error ?: @"Check the local network and port, then try again.");
    } else {
        [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
            completionHandler:^(__unused BOOL granted, __unused NSError *notificationError) {}];
    }
    [self reload];
}

- (void)confirmLAN:(BOOL)enabled
{
    if (!enabled) {
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:WQMCPAllowLANPreference];
        if (WQMCPSharedServer().isRunning) [self startServer:YES];
        [self reload];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Enable Wi-Fi MCP?"
        message:@"MCP traffic uses plain HTTP. Other devices on this network may observe the bearer token and file contents. Enable only on a network you trust."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) { [self reload]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Enable Wi-Fi" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:WQMCPAllowLANPreference];
        if (WQMCPSharedServer().isRunning) [self startServer:YES];
        [self reload];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"wq-mcp-setting"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"wq-mcp-setting"];
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
    WQMCPServer *server = WQMCPSharedServer();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (indexPath.section == 0 && indexPath.row < 2) {
        BOOL first = indexPath.row == 0;
        return [self cellForToggle:indexPath title:first ? @"MCP server" : @"Allow Wi-Fi clients"
                           symbol:first ? @"point.3.connected.trianglepath.dotted" : @"wifi"
                            value:first ? server.isRunning : [defaults boolForKey:WQMCPAllowLANPreference]
                           action:^(BOOL on) { first ? [self startServer:on] : [self confirmLAN:on]; }];
    }
    if (indexPath.section == 0) {
        content.text = indexPath.row == 2 ? @"On this iPhone" : @"Wi-Fi address";
        content.image = [UIImage systemImageNamed:indexPath.row == 2 ? @"iphone" : @"wifi"];
        content.secondaryText = indexPath.row == 2 ? (server.loopbackURL ?: @"Start the server to show the URL")
                                                    : (server.lanURL ?: @"Not exposed to Wi-Fi");
        cell.contentConfiguration = content;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (indexPath.section == 1 && indexPath.row < 2) {
        BOOL read = indexPath.row == 0;
        return [self cellForToggle:indexPath title:read ? @"MCP read files" : @"MCP request changes"
                           symbol:read ? @"eye" : @"pencil"
                            value:read ? WQMCPReadAccessEnabled() : WQMCPWriteAccessEnabled()
                           action:^(BOOL on) { read ? WQMCPSetReadAccessEnabled(on) : WQMCPSetWriteAccessEnabled(on); }];
    }
    if (indexPath.section == 1 && indexPath.row == 2) {
        content.text = @"Copy bearer token";
        content.image = [UIImage systemImageNamed:@"key.horizontal"];
        content.secondaryText = @"Hidden until copied";
        cell.contentConfiguration = content;
        return cell;
    }
    if (indexPath.section == 1) {
        content.text = @"Rotate bearer token";
        content.image = [UIImage systemImageNamed:@"arrow.clockwise.circle"];
        content.secondaryText = @"Disconnects configured clients";
        cell.contentConfiguration = content;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    NSArray *pending = [[WQMCPApprovalStore sharedStore] pendingRequests];
    content.text = @"Review pending requests";
    content.image = [UIImage systemImageNamed:@"checklist"];
    content.secondaryText = [NSString stringWithFormat:@"%lu waiting", (unsigned long)pending.count];
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row >= 2) {
        NSString *url = indexPath.row == 2 ? WQMCPSharedServer().loopbackURL : WQMCPSharedServer().lanURL;
        if (url.length) {
            UIPasteboard.generalPasteboard.string = url;
            WQMCPAlert(self, @"MCP address copied", url);
        }
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 2) {
        UIPasteboard.generalPasteboard.string = WQMCPSharedServer().token;
        WQMCPAlert(self, @"Bearer token copied", @"Paste it into the MCP client Authorization header. Do not share it with untrusted devices.");
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 3) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Rotate bearer token?"
            message:@"All clients using the current token will lose access. The new token will be available to copy here."
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Rotate" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            NSString *previous = WQMCPSharedServer().token;
            NSString *current = [WQMCPSharedServer() rotateToken];
            [self reload];
            if ([current isEqualToString:previous]) WQMCPAlert(self, @"Token unchanged", @"The Keychain could not save a new token. The current token remains active.");
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 2) [self.navigationController pushViewController:[WQMCPPendingViewController new] animated:YES];
}

@end

@implementation WQMCPPendingViewController {
  NSArray<NSDictionary<NSString *, id> *> *_requests;
}

- (instancetype)init
{
  if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = @"Pending changes";
  return self;
}

- (void)viewWillAppear:(BOOL)animated
{
  [super viewWillAppear:animated];
  _requests = [[WQMCPApprovalStore sharedStore] pendingRequests];
  [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return (NSInteger)_requests.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
  return _requests.count ? @"Nothing changes until you approve the request in WQFiles. Stale or expired previews are refused." : @"No requests waiting for approval.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"wq-mcp-pending"];
  if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"wq-mcp-pending"];
  NSDictionary *request = _requests[(NSUInteger)indexPath.row];
  NSDictionary *summary = request[@"summary"];
  UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
  content.text = WQMCPHumanOperation(request[@"operation"]);
  content.secondaryText = [NSString stringWithFormat:@"%@ · %@ items", WQMCPSize([summary[@"bytes"] unsignedLongLongValue]), summary[@"item_count"] ?: @0];
  content.image = [UIImage systemImageNamed:@"doc.badge.gearshape"];
  cell.contentConfiguration = content;
  cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
  [tableView deselectRowAtIndexPath:indexPath animated:YES];
  [self.navigationController pushViewController:[[WQMCPReviewViewController alloc] initWithRequestID:_requests[(NSUInteger)indexPath.row][@"id"]] animated:YES];
}

@end

@implementation WQMCPReviewViewController {
  NSString *_requestID;
  NSDictionary<NSString *, id> *_request;
  NSArray<NSDictionary<NSString *, id> *> *_manifest;
  BOOL _executing;
  BOOL _reviewedManifestEnd;
}

- (instancetype)initWithRequestID:(NSString *)requestID
{
  if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
    _requestID = [requestID copy];
    self.title = @"Review change";
  }
  return self;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.tableView.rowHeight = UITableViewAutomaticDimension;
  self.tableView.estimatedRowHeight = 70;
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
}

- (void)viewWillAppear:(BOOL)animated
{
  [super viewWillAppear:animated];
  _reviewedManifestEnd = NO;
  [self reloadRequest];
}

- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  [self updateManifestReviewState];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
  [self updateManifestReviewState];
}

- (void)updateManifestReviewState
{
  if (_reviewedManifestEnd || !_manifest.count || !self.isViewLoaded) return;
  NSIndexPath *lastPath = [NSIndexPath indexPathForRow:(NSInteger)_manifest.count - 1 inSection:2];
  CGRect lastRect = [self.tableView rectForRowAtIndexPath:lastPath];
  CGFloat visibleBottom = self.tableView.contentOffset.y + self.tableView.bounds.size.height - self.tableView.adjustedContentInset.bottom;
  if (CGRectGetMaxY(lastRect) <= visibleBottom + 1) {
    _reviewedManifestEnd = YES;
    self.navigationItem.rightBarButtonItem.enabled = [_request[@"status"] isEqualToString:@"pending"] && !_executing;
    self.navigationItem.rightBarButtonItem.title = @"Approve…";
  }
}

- (void)reloadRequest
{
  _request = [[WQMCPApprovalStore sharedStore] requestWithID:_requestID];
  _manifest = [_request[@"manifest"] isKindOfClass:NSArray.class] ? _request[@"manifest"] : @[];
  BOOL pending = [_request[@"status"] isEqualToString:@"pending"] && !_executing;
  self.navigationItem.rightBarButtonItem = pending
    ? [[UIBarButtonItem alloc] initWithTitle:_reviewedManifestEnd ? @"Approve…" : @"Review all paths" style:UIBarButtonItemStylePlain target:self action:@selector(confirmApproval)] : nil;
  self.navigationItem.rightBarButtonItem.enabled = pending && _reviewedManifestEnd;
  self.toolbarItems = pending ? @[[[UIBarButtonItem alloc] initWithTitle:@"Reject" style:UIBarButtonItemStylePlain target:self action:@selector(reject)]] : @[];
  [self.navigationController setToolbarHidden:!pending animated:YES];
  [self.tableView reloadData];
}

- (void)viewWillDisappear:(BOOL)animated
{
  [super viewWillDisappear:animated];
  [self.navigationController setToolbarHidden:YES animated:animated];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return section == 0 ? 1 : section == 1 ? 1 : (NSInteger)_manifest.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
  return section == 0 ? @"Operation" : section == 1 ? @"Arguments / content" : @"Complete affected-file manifest";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
  if (section != 2) return nil;
  return @"Scroll to the end of this complete manifest to enable approval. Every affected path is listed above. Each file is checked again before execution. Changes to the preview cause a refusal; an operation may stop part-way if another app writes while it runs. No transaction can freeze other apps’ filesystem activity.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"wq-mcp-review"];
  if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"wq-mcp-review"];
  UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
  content.textProperties.numberOfLines = 0;
  content.secondaryTextProperties.numberOfLines = 0;
  cell.accessoryType = UITableViewCellAccessoryNone;
  if (indexPath.section == 0) {
    NSDictionary *summary = _request[@"summary"];
    NSString *warning = [summary[@"contains_unrecoverable_deletion"] boolValue] ? @"\nNo recovery copy is kept for the selected clearing operation." : @"";
    content.text = WQMCPHumanOperation(_request[@"operation"] ?: @"Unavailable");
    content.secondaryText = [NSString stringWithFormat:@"Status: %@\n%@ · %@ paths%@", _request[@"status"] ?: @"missing",
      WQMCPSize([summary[@"bytes"] unsignedLongLongValue]), @(_manifest.count), warning];
    if (_request[@"result"]) {
      NSData *encoded = [NSJSONSerialization dataWithJSONObject:_request[@"result"] options:NSJSONWritingPrettyPrinted error:nil];
      content.secondaryText = [content.secondaryText stringByAppendingFormat:@"\n%@", [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding] ?: @""];
    }
  } else if (indexPath.section == 1) {
    NSDictionary *arguments = _request[@"arguments"] ?: @{};
    NSMutableDictionary *display = [arguments mutableCopy];
    [display removeObjectForKey:@"targets"];
    [display removeObjectForKey:@"preconditions"];
    [display removeObjectForKey:@"container_identity"];
    NSString *encodedData = [display[@"data_base64"] isKindOfClass:NSString.class] ? display[@"data_base64"] : nil;
    if (encodedData) {
      NSData *data = [[NSData alloc] initWithBase64EncodedString:encodedData options:0];
      NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
      [display removeObjectForKey:@"data_base64"];
      display[@"proposed_content"] = text ?: [NSString stringWithFormat:@"Binary content: %@; tap to inspect Base64.", WQMCPSize(data.length)];
    }
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:display options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    content.text = @"Requested arguments";
    NSString *text = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding] ?: @"Unavailable";
    content.secondaryText = text.length > 1200 ? [[text substringToIndex:1200] stringByAppendingString:@"\nTap to inspect full content."] : text;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
  } else {
    NSDictionary *item = _manifest[(NSUInteger)indexPath.row];
    content.text = item[@"path"];
    NSString *owner = item[@"app_name"] ?: item[@"app_bundle_id"];
    NSString *bundleID = item[@"app_bundle_id"];
    NSString *ownerLabel = owner.length ? [NSString stringWithFormat:@" · %@%@", owner, bundleID.length && ![owner isEqual:bundleID] ? [NSString stringWithFormat:@" (%@)", bundleID] : @""] : @"";
    content.secondaryText = [NSString stringWithFormat:@"%@ · %@%@", item[@"type"] ?: @"item", WQMCPSize([item[@"bytes"] unsignedLongLongValue]), ownerLabel];
  }
  cell.contentConfiguration = content;
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
  [tableView deselectRowAtIndexPath:indexPath animated:YES];
  if (indexPath.section != 1) return;
  NSData *encoded = [NSJSONSerialization dataWithJSONObject:_request[@"arguments"] ?: @{} options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
  UIViewController *viewer = [UIViewController new];
  viewer.title = @"Full arguments";
  UITextView *text = [[UITextView alloc] initWithFrame:CGRectZero];
  text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
  text.adjustsFontForContentSizeCategory = YES;
  text.editable = NO;
  text.text = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding];
  text.backgroundColor = UIColor.systemBackgroundColor;
  viewer.view = text;
  [self.navigationController pushViewController:viewer animated:YES];
}

- (void)reject
{
  if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !self.view.window) return;
  [[WQMCPApprovalStore sharedStore] rejectRequest:_requestID];
  [NSNotificationCenter.defaultCenter postNotificationName:WQMCPRequestsChangedNotification object:nil];
  [self reloadRequest];
}

- (void)confirmApproval
{
  if (_executing || !_reviewedManifestEnd || UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !self.view.window) return;
  [self reloadRequest];
  if (![_request[@"status"] isEqualToString:@"pending"]) return;
  NSDictionary *summary = _request[@"summary"];
  NSString *message = [NSString stringWithFormat:@"Approve %@ for the %lu paths shown in the complete manifest (%@)?%@",
    WQMCPHumanOperation(_request[@"operation"]), (unsigned long)_manifest.count, WQMCPSize([summary[@"bytes"] unsignedLongLongValue]),
    [summary[@"contains_unrecoverable_deletion"] boolValue] ? @"\nThis clearing operation cannot be undone." : @""];
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Apply this request?" message:message preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"Approve and apply" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
    [self executeApproval];
  }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)executeApproval
{
  if (_executing || !_reviewedManifestEnd || UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !self.view.window) return;
  NSString *error = nil;
  if (![[WQMCPApprovalStore sharedStore] approveRequest:_requestID error:&error]) {
    WQMCPAlert(self, @"Not approved", error ?: @"Request a fresh preview.");
    [self reloadRequest];
    return;
  }
  NSDictionary *request = [[WQMCPApprovalStore sharedStore] claimApprovedRequest:_requestID];
  if (!request) {
    WQMCPAlert(self, @"Not started", @"This request is no longer available. No automatic retry will occur.");
    [self reloadRequest];
    return;
  }
  _executing = YES;
  [self reloadRequest];
  __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
  task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQFiles MCP approved change" expirationHandler:^{
    if (task != UIBackgroundTaskInvalid) {
      [UIApplication.sharedApplication endBackgroundTask:task];
      task = UIBackgroundTaskInvalid;
    }
  }];
  dispatch_async(wq_io(), ^{
    NSString *failure = nil;
    NSDictionary *result = WQMCPExecuteApprovedRequest(request, &failure);
    [[WQMCPApprovalStore sharedStore] finishRequest:request[@"id"] result:result ?: @{@"message": failure ?: @"The operation failed or was interrupted."} success:result != nil];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (task != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:task];
        task = UIBackgroundTaskInvalid;
      }
      self->_executing = NO;
      [NSNotificationCenter.defaultCenter postNotificationName:WQMCPRequestsChangedNotification object:nil];
      [self reloadRequest];
      if (self.view.window) WQMCPAlert(self, result ? @"Change completed" : @"Change not completed", result ? @"See the stored result below. The MCP client can query this request ID." : failure ?: @"Open the WQFiles Log for details.");
    });
  });
}

@end

UIViewController *WQMCPSettingsController(void)
{
  return [WQMCPSettingsViewController new];
}

void WQMCPOpenApprovals(NSString *_Nullable requestID)
{
  dispatch_async(dispatch_get_main_queue(), ^{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
      if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
      UIWindowScene *windowScene = (UIWindowScene *)scene;
      UIWindow *window = nil;
      for (UIWindow *candidate in windowScene.windows) if (candidate.isKeyWindow) { window = candidate; break; }
      UIViewController *host = window.rootViewController;
      while (host.presentedViewController) host = host.presentedViewController;
      if (!host) continue;
      UIViewController *controller = requestID.length ? [[WQMCPReviewViewController alloc] initWithRequestID:requestID] : [WQMCPPendingViewController new];
      UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:controller];
      navigation.modalPresentationStyle = UIModalPresentationPageSheet;
      [host presentViewController:navigation animated:YES completion:nil];
      break;
    }
  });
}

@interface WQMCPNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation WQMCPNotificationDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response withCompletionHandler:(void (^)(void))completionHandler
{
    WQMCPOpenApprovals(response.notification.request.content.userInfo[@"request_id"]);
    completionHandler();
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler
{
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}

@end

static WQMCPNotificationDelegate *WQMCPNotificationHandler(void)
{
    static WQMCPNotificationDelegate *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handler = [WQMCPNotificationDelegate new]; });
    return handler;
}

void WQMCPConfigureNotifications(void)
{
    UNUserNotificationCenter.currentNotificationCenter.delegate = WQMCPNotificationHandler();
}

void WQMCPNotifyPendingApproval(NSString *requestID)
{
    if (!requestID.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) return;
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = @"WQ Files";
        content.body = @"An MCP file change is waiting for your review.";
        content.userInfo = @{ @"request_id": requestID };
        UNTimeIntervalNotificationTrigger *trigger = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:1 repeats:NO];
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:[@"WQFilesMCPPending-" stringByAppendingString:requestID] content:content trigger:trigger];
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request withCompletionHandler:nil];
    });
}
