//
//  ClipSkipField.swift
//  DrawThingsStudio
//
//  CLIP Skip control for SD 1.x / SDXL generation settings.
//

import SwiftUI

struct ClipSkipField: View {
    /// nil means Draw Things' default (1, no layers skipped).
    @Binding var value: Int?
    var accessibilityIdentifier: String = "clipSkip"

    static let range = DrawThingsGenerationConfig.clipSkipRange

    private var stepperValue: Binding<Int> {
        Binding(
            get: { value ?? 1 },
            set: { value = $0 == 1 ? nil : $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CLIP Skip").font(.caption).foregroundColor(.neuTextSecondary)
            Stepper(value: stepperValue, in: Self.range) {
                Text("\(value ?? 1)")
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 20, alignment: .leading)
            }
            .accessibilityLabel("CLIP Skip")
            .accessibilityValue("\(value ?? 1)")
            .accessibilityIdentifier(accessibilityIdentifier)
        }
        .help("SD 1.x and SDXL only. Use 2 for Illustrious and Pony based models; 1 skips nothing. Ignored by Flux and other models without CLIP.")
    }
}
