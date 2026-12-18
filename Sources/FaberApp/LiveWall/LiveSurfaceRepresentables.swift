#if DirectStudio && !FABER_APP_STORE
import AppKit
import FaberRuntime
import SwiftUI
#if canImport(Virtualization)
import Virtualization
#endif

// MARK: - Minimal VZVirtualMachineView NSViewRepresentable (macOS / Linux VM Surface)

#if canImport(Virtualization)
/// Thin `VZVirtualMachineView` bridge for rendering a live macOS or Linux VM attached to the Workbench/Live Wall.
struct LiveVMSurfaceView: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let vmView = VZVirtualMachineView(frame: .zero)
        vmView.capturesSystemKeys = false
        vmView.automaticallyReconfiguresDisplay = true
        vmView.virtualMachine = virtualMachine
        return vmView
    }

    func updateNSView(_ vmView: VZVirtualMachineView, context: Context) {
        if vmView.virtualMachine !== virtualMachine {
            vmView.virtualMachine = virtualMachine
        }
    }
}
#endif
#endif
