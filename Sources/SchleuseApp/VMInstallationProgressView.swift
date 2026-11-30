import SwiftUI

/// Pinned above the settings form, including when that form is scrolled down.
struct VMInstallationProgressView: View {
    let title: String
    let fraction: Double?
    var detail: String?
    var failure: String?
    var notice: String?
    var complete = false
    var cancel: (() -> Void)?
    var start: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if failure == nil, let fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let failure {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let fraction { ProgressView(value: fraction).tint(complete ? .green : .accentColor) }
                else { ProgressView().progressViewStyle(.linear) }
                if let detail { Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let start { Button(VML("Запустить среду"), action: start).buttonStyle(.borderedProminent) }
            if let cancel { Button(VML("Отменить скачивание"), action: cancel) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
