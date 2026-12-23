import Foundation
import Darwin
import SFInkCanvas
import SFOCRFeature

/// Lightweight memory-pressure coordinator keeping unsigned sideloaded builds safely under
/// iPadOS's per-process Jetsam limit (~3-4 GB without `increased-memory-limit` entitlement).
enum MemoryBudgetCoordinator {
    /// Threshold above which formula atlas caches are proactively cleared before heavy operations.
    private static let highWaterMarkMB: Double = 1800.0

    /// Reads the current process's physical memory footprint (`phys_footprint`) in MiB via Mach.
    static func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    /// Proactively trims reclaimable caches (idle ONNX session, non-current PDF tiles, and
    /// optionally formula textures under high pressure) before heavy operations such as opening
    /// Split Compare or running multi-page offscreen PDF export.
    static func prepareForHeavyOperation(canvas: CanvasMetalView?, keepPageIndex: Int) {
        // 1. Always release the ~600 MB ONNX Runtime session if resident.
        FormulaRecognitionService.shared.releaseMemory()

        // 2. Trim cached PDF tiles belonging to non-active pages.
        canvas?.compositor.pdfRasterizer.trimCache(keepingPage: keepPageIndex, maxRetained: 24)

        // 3. Under elevated footprint, also drop formula textures (they re-render on demand).
        if currentFootprintMB() >= highWaterMarkMB {
            canvas?.compositor.formulaBridge.clear()
        }
    }
}
