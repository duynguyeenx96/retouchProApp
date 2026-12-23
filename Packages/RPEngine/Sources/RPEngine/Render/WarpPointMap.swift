import CoreGraphics

/// Where the face and head reshape puts each point of the photo, and back: the
/// mesh ``WarpRenderNode`` draws, solved on the CPU. For clicks on the edited
/// picture, whose tools store points of the original.
public struct WarpPointMap: Sendable {
    private let grid: [CGPoint]
    private let gridWidth: Int
    private let imageSize: CGSize

    /// `nil` when the request moves nothing.
    init?(control: MLSDeformation.ControlPoints?, quality: RenderQuality, imageSize: CGSize) {
        guard let control, control.count > 0, imageSize.width > 0, imageSize.height > 0 else {
            return nil
        }
        let options = FaceReshape.options(for: quality)
        grid = MLSDeformation.grid(control: control, options: options, imageSize: imageSize)
        gridWidth = options.gridWidth
        self.imageSize = imageSize
    }

    /// A point of the original → where the edited picture shows it. Pixels.
    public func edited(_ point: CGPoint) -> CGPoint {
        MLSDeformation.interpolate(
            grid: grid, gridWidth: gridWidth, gridHeight: gridWidth, at: point,
            imageSize: imageSize)
    }

    /// A point of the edited picture → the point of the original shown there.
    public func original(_ point: CGPoint) -> CGPoint {
        var guess = point
        for _ in 0..<30 {
            let shown = edited(guess)
            let step = CGPoint(x: point.x - shown.x, y: point.y - shown.y)
            guess = CGPoint(x: guess.x + step.x, y: guess.y + step.y)
            if abs(step.x) + abs(step.y) < 0.01 { break }
        }
        return guess
    }
}
