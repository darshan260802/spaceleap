import AssistantCore
import SwiftUI

struct DrawingComparisonView: View {
    let model: AppModel

    var body: some View {
        let comparison = model.drawingComparison
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(comparison.modelName.isEmpty ? model.settings.provider.model : comparison.modelName).font(.ui(15, .semibold))
                    Text("Draws \(DrawingComparison.requests.count) things both ways, which takes 40 to 60 requests to your model. Nothing from your screen is sent.").font(.ui(12)).foregroundStyle(.secondary)
                }
                Spacer()
                if comparison.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop") { comparison.stop() }
                } else {
                    Button(comparison.rows.isEmpty ? "Start" : "Start Again") { model.compareDrawings() }.disabled(model.settings.provider.model.isEmpty)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 12)
            Divider()
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 18) {
                    GridRow {
                        heading("Earlier", comparison.summary(isNew: false))
                        heading("New", comparison.summary(isNew: true))
                    }
                    ForEach(comparison.rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.id).font(.ui(13, .medium))
                            HStack(alignment: .top, spacing: 16) {
                                Drawn(attempt: row.before, isRunning: comparison.isRunning)
                                Drawn(attempt: row.after, isRunning: comparison.isRunning)
                            }
                        }
                        .gridCellColumns(2)
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 520, idealHeight: 760)
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(13, .semibold))
            Text(detail.isEmpty ? " " : detail).font(.ui(12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Drawn: View {
    let attempt: DrawingComparison.Attempt?
    let isRunning: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.06))
            if let picture = attempt?.picture { PictureView(picture: picture).padding(12) }
            else if let attempt { Text(attempt.note).font(.ui(12)).foregroundStyle(Theme.faint).multilineTextAlignment(.center).padding(16) }
            else if isRunning { ProgressView().controlSize(.small).environment(\.colorScheme, .dark) }
        }
        .aspectRatio(5 / 3, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }
}

/// A finished drawing at whatever size there is room for.
struct PictureView: View {
    let picture: Artwork

    var body: some View {
        Canvas { canvas, size in
            let scale = min(size.width / picture.size.width, size.height / picture.size.height), fitted = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            InkArtist.sketch(picture, in: CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2, width: fitted.width, height: fitted.height), age: 10, canvas)
        }
    }
}
