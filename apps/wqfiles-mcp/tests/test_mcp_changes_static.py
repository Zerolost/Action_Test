import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "WQMCPChanges.m").read_text()


class MCPChangeSafetyTests(unittest.TestCase):
    def test_execution_requires_approved_unexpired_one_shot_request(self):
        body = SOURCE[SOURCE.index("NSDictionary<NSString *, id> *WQMCPExecuteApprovedRequest"):]
        self.assertIn('requestWithID:requestID', body)
        self.assertIn('[stored[@"status"] isEqual:@"approved"]', body)
        self.assertIn('expiresAt', body)
        self.assertIn('claimApprovedRequest:requestID', body)
        self.assertIn('finishRequest:requestID', body)

    def test_stale_manifest_is_rejected_before_dispatch(self):
        self.assertIn('WQMCPFresh(args, manifest, error)', SOURCE)
        self.assertIn('WQMCPSameManifest(manifest, actual, error)', SOURCE)
        self.assertIn('WQMCPSnapshot(&before)', SOURCE)
        self.assertIn('WQMCPValidateParents(args[@"parents"]', SOURCE)

    def test_cache_cleanup_never_calls_dynamic_recursive_purge(self):
        self.assertNotIn('wq_purge_contents', SOURCE)
        self.assertIn('openat(parentFD', SOURCE)
        self.assertIn('O_NOFOLLOW', SOURCE)
        self.assertIn('fstatat(current, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW)', SOURCE)
        self.assertIn('unlinkat(current, leaf.fileSystemRepresentation, AT_REMOVEDIR)', SOURCE)

    def test_ordinary_delete_uses_backup_preserving_api_per_manifest_item(self):
        start = SOURCE.index('static BOOL WQMCPDeleteOrdinary')
        end = SOURCE.index('static BOOL WQMCPCreateArchive', start)
        delete = SOURCE[start:end]
        self.assertIn('wq_delete_expecting_version(path, item[@"identity"], apiVersion, &itemError)', delete)
        self.assertNotIn('wq_delete_tree_expecting', delete)
        self.assertIn('WQMCPSnapshot(&st)', delete)

    def test_cache_paths_are_pinned_through_every_no_follow_ancestor(self):
        self.assertIn('WQMCPOpenPinnedParent(parentPath, parents, error)', SOURCE)
        self.assertIn('openat(current, part.fileSystemRepresentation, O_SEARCH | O_NOFOLLOW', SOURCE)
        self.assertIn('WQMCPRootStillNamed(parent, rootPath, rootItem, parents, error)', SOURCE)

    def test_preserved_cache_root_must_match_only_approved_remaining_entries(self):
        self.assertIn('WQMCPPreservedRootMatchesManifest(root, rootPath, manifest)', SOURCE)

    def test_recursive_copy_and_move_are_refused(self):
        self.assertIn('Folder copy and move are disabled in MCP', SOURCE)
        self.assertNotIn('wq_copy_tree_new(source, destination', SOURCE)

    def test_manifest_carries_cache_container_attribution(self):
        self.assertIn('copy[@"app_bundle_id"] = owner', SOURCE)

    def test_no_remote_approval_or_unsafe_app_restore_path(self):
        self.assertNotIn('approveRequest:', SOURCE)
        self.assertIn('Restore app backups in the phone Apps UI', SOURCE)
        self.assertIn('Extract ZIPs in the phone file browser', SOURCE)

    def test_change_permissions_and_delete_toggle_are_rechecked(self):
        self.assertIn('WQMCPReadAccessEnabled()', SOURCE)
        self.assertIn('WQMCPWriteAccessEnabled()', SOURCE)
        self.assertIn('wq_deleting_allowed()', SOURCE)
        self.assertIn('Delete permission was turned off after approval.', SOURCE)


if __name__ == "__main__":
    unittest.main()
