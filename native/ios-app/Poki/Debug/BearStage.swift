#if DEBUG
import SwiftUI

/// `-pokiScreen bear`: the three-dimensional bear large, in the outfit it wears, waving every few
/// seconds, so each piece can be checked through the wave. `-pokiBearFrame N` holds one frame.
struct BearStage: View {
    private let heldFrame = UserDefaults.standard.string(forKey: "pokiBearFrame").flatMap { value -> Double? in
        guard let frame = Double(value), frame >= 0, Int32(exactly: frame.rounded(.up)) != nil else { return nil }
        return frame
    }
    @State private var pokes = 0

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            ModelBear(act: .ready, side: 340, pokes: pokes, heldFrame: heldFrame) { Color.clear }
                .frame(width: 340, height: 340)
        }
        .task {
            guard heldFrame == nil else { return }
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                pokes += 1
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}
#endif
