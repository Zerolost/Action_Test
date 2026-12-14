#import <UIKit/UIKit.h>

// Reapplies the pre-restore safety state after an interrupted restore.
// Call on the serial I/O queue before presenting the result to the user.
NSString *_Nullable wq_recover_interrupted_restore(void);
NSDictionary<NSString *, id> *_Nullable wq_mcp_execute_app_operation(NSString * _Nonnull operation,
    NSDictionary<NSString *, id> * _Nonnull arguments, NSString *_Nullable *_Nullable errorText);

@interface WQAppsViewController : UITableViewController <UISearchResultsUpdating>
// Opens Apps and, once the list is read, offers to restore this app's backup
// (from the App Backups long-press menu).
- (nonnull instancetype)initRestoringBundleID:(nonnull NSString *)bundleID;
@end
