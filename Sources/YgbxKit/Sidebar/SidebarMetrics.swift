import CoreGraphics

/// Sidebar-scoped metrics for the 2027-01-02 sidebar style pass.
///
/// Kept beside the sidebar views so the app-wide `Theme.swift` grid stays
/// untouched; every value here is a sidebar-only refinement.
enum SidebarRowHeight {
    /// Archived record rows (was `Theme.sidebarArchiveRowHeight` 36).
    static let archive: CGFloat = 32
}
