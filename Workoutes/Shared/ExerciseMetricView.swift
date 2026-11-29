import SwiftUI

struct ExerciseMetricView: View {
    let systemImage: String
    let value: String
    let label: String
    var compact = false
    var labelColor: Color? = nil

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            Image(systemName: systemImage)
                .font((compact ? Font.body : .title3).weight(.semibold))
                .frame(width: compact ? 18 : 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(label.uppercased())
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(labelColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value)")
    }
}

struct ExerciseBumpBadge: View {
    let color: Color

    var body: some View {
        Image(systemName: "arrow.up.right.circle")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 26, height: 26)
            .background(color.opacity(0.14), in: Circle())
            .accessibilityLabel("Bump enabled")
    }
}
