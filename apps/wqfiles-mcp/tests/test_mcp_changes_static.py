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

    def test_hybrid_approach_uses_full_manifest_or_marked_scope(self):
        self.assertIn('WQMCPFullManifestItemLimit = 200', SOURCE)
        self.assertIn('WQMCPFullManifestByteLimit = 50ULL * 1024 * 1024', SOURCE)
        self.assertIn('WQMCPManifestLimitError', SOURCE)
        self.assertIn('summary[@"approval_mode"] = @"scope"', SOURCE)
        self.assertIn('summary[@"approval_mode"] = @"full"', SOURCE)
        self.assertIn('summary[@"scope_complete"] = @(scopeComplete)', SOURCE)

    def test_scope_approval_revalidates_roots_containers_and_destinations(self):
        scope = SOURCE[SOURCE.index('static BOOL WQMCPVerifyScope'):SOURCE.index('static BOOL WQMCPPathMatches')]
        self.assertIn('WQMCPValidateParents', scope)
        self.assertIn('WQMCPContainer(container[@"container"], container[@"bundle_id"])', scope)
        self.assertIn('wq_identity_for_stat(&st)', scope)
        self.assertIn('errno != ENOENT', scope)

    def test_full_capability_operations_are_supported(self):
        for name in ('backup_app', 'backup_group', 'restore_app_backup', 'extract_archive', 'move', 'rename', 'copy'):
            self.assertIn('@"' + name + '"', SOURCE)
        self.assertIn('WQMCPExtractArchive', SOURCE)
        self.assertIn('wq_zip_extract(zipPath, local, io', SOURCE)
        self.assertIn('wq_copy_tree_new(source, destination, nil, &fileError)', SOURCE)
        self.assertIn('wq_move_batch(@[args[@"source"]]', SOURCE)
        self.assertIn('wq_rename_expecting(path, args[@"new_name"], rootIdentity, &fileError)', SOURCE)
        self.assertIn('wq_delete_tree_expecting(path, rootIdentity', SOURCE)

    def test_scope_cache_cleanup_uses_expected_identity_only(self):
        self.assertIn('wq_purge_contents_expecting(rootPath, st.st_dev, st.st_ino', SOURCE)
        self.assertNotIn('wq_purge_contents(', SOURCE)
        self.assertNotIn('wq_purge_contents_keeping_metadata', SOURCE)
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

    def test_manifest_carries_cache_container_attribution(self):
        self.assertIn('copy[@"app_bundle_id"] = owner', SOURCE)

    def test_no_remote_approval_or_execute_tool(self):
        self.assertNotIn('approveRequest:', SOURCE)
        self.assertIn('WQMCPExecuteApprovedRequest', SOURCE)

    def test_change_permissions_and_delete_toggle_are_rechecked(self):
        self.assertIn('WQMCPReadAccessEnabled()', SOURCE)
        self.assertIn('WQMCPWriteAccessEnabled()', SOURCE)
        self.assertIn('wq_deleting_allowed()', SOURCE)
        self.assertIn('Delete permission was turned off after approval.', SOURCE)


if __name__ == "__main__":
    unittest.main()
