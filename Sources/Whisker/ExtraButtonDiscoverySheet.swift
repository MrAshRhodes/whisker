import SwiftUI
import WhiskerCore

struct ExtraButtonDiscoverySheet: View {
    @ObservedObject var discovery: ExtraButtonDiscoveryController
    @Binding var settings: DeviceSettings
    let deviceID: String
    let deviceName: String
    let requestPermission: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Extra Button Discovery").font(.title2.bold())
            Text(deviceName).font(.headline)
            Text("Diagnostic only: it shows what this mouse describes to macOS and doesn't remap anything. Its buttons keep doing what they normally do. No mouse model, firmware or connection has been verified on hardware.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Enable discovery for this mouse", isOn: $settings.extraButtons.discoveryEnabled)
            Text("Needs Input Monitoring, even with one mouse. Only the mouse's own button and media-key controls can be watched; keyboard parts of the same device are listed but never opened. Nothing is written to the device or saved from this session.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(discovery.message).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Inspect") { discovery.start(deviceID: deviceID) }
                    .disabled(!settings.extraButtons.discoveryEnabled || discovery.isInspecting || !settings.enabled)
                Button("Stop and Clear") { discovery.stop() }.disabled(!discovery.isInspecting)
                Button("Allow Input Monitoring…", action: requestPermission)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if discovery.isInspecting {
                        Text("\(discovery.keyboardInterfaces) related keyboard interfaces — metadata only")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(discovery.interfaces) { interface in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(interface.label).font(.headline)
                            ForEach(interface.collections, id: \.self) { collection in
                                Text("Collection: \(collection)").font(.caption.monospaced())
                            }
                            if interface.controls.isEmpty {
                                Text("No Button/Consumer controls described. This is not evidence that no extra controls exist.")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(interface.controls) { control in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(control.identity.namespace):\(control.identity.control)")
                                        .font(.caption.monospaced()).textSelection(.enabled)
                                    Text(control.status.label).font(.callout).monospacedDigit()
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("The primary button, keyboard keys, and controls that aren't simply on or off, or can't be told apart, are never watched. Remapping these controls isn't available yet.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Done", action: onClose).keyboardShortcut(.cancelAction) }
        }
        .padding(24).frame(width: 650, height: 640)
        .onAppear { discovery.stop(reason: "Off. Enable discovery, then choose Inspect.") }
        .onDisappear { discovery.stop() }
        .onChange(of: settings.extraButtons.discoveryEnabled) { _, _ in discovery.stop() }
    }
}
