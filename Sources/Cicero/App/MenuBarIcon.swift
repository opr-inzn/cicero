import AppKit

enum MenuBarIcon {
    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 17.32, height: 16), flipped: true) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 13.258, y: 16.000))
            path.curve(to: NSPoint(x: 16.710, y: 12.488), controlPoint1: NSPoint(x: 15.231, y: 16.000), controlPoint2: NSPoint(x: 15.882, y: 14.757))
            path.line(to: NSPoint(x: 15.566, y: 12.488))
            path.curve(to: NSPoint(x: 13.692, y: 14.777), controlPoint1: NSPoint(x: 15.073, y: 13.889), controlPoint2: NSPoint(x: 14.580, y: 14.777))
            path.curve(to: NSPoint(x: 13.060, y: 13.514), controlPoint1: NSPoint(x: 12.883, y: 14.777), controlPoint2: NSPoint(x: 12.863, y: 14.126))
            path.line(to: NSPoint(x: 15.605, y: 5.899))
            path.line(to: NSPoint(x: 11.107, y: 5.899))
            path.line(to: NSPoint(x: 10.890, y: 6.846))
            path.line(to: NSPoint(x: 12.370, y: 6.885))
            path.curve(to: NSPoint(x: 12.982, y: 8.030), controlPoint1: NSPoint(x: 13.001, y: 6.905), controlPoint2: NSPoint(x: 13.317, y: 7.063))
            path.line(to: NSPoint(x: 11.305, y: 12.962))
            path.curve(to: NSPoint(x: 13.258, y: 16.000), controlPoint1: NSPoint(x: 10.851, y: 14.284), controlPoint2: NSPoint(x: 11.127, y: 16.000))
            path.close()
            path.move(to: NSPoint(x: 4.518, y: 16.000))
            path.curve(to: NSPoint(x: 9.194, y: 12.488), controlPoint1: NSPoint(x: 6.550, y: 16.000), controlPoint2: NSPoint(x: 8.227, y: 15.152))
            path.line(to: NSPoint(x: 8.089, y: 12.488))
            path.curve(to: NSPoint(x: 5.070, y: 14.382), controlPoint1: NSPoint(x: 7.477, y: 13.573), controlPoint2: NSPoint(x: 6.451, y: 14.382))
            path.curve(to: NSPoint(x: 2.150, y: 11.166), controlPoint1: NSPoint(x: 3.196, y: 14.382), controlPoint2: NSPoint(x: 2.150, y: 13.356))
            path.curve(to: NSPoint(x: 6.136, y: 6.708), controlPoint1: NSPoint(x: 2.150, y: 10.062), controlPoint2: NSPoint(x: 2.624, y: 6.708))
            path.curve(to: NSPoint(x: 7.813, y: 6.984), controlPoint1: NSPoint(x: 6.846, y: 6.708), controlPoint2: NSPoint(x: 7.418, y: 6.806))
            path.curve(to: NSPoint(x: 6.945, y: 8.247), controlPoint1: NSPoint(x: 7.280, y: 7.201), controlPoint2: NSPoint(x: 6.945, y: 7.674))
            path.curve(to: NSPoint(x: 8.326, y: 9.549), controlPoint1: NSPoint(x: 6.945, y: 8.996), controlPoint2: NSPoint(x: 7.556, y: 9.549))
            path.curve(to: NSPoint(x: 9.726, y: 8.069), controlPoint1: NSPoint(x: 9.095, y: 9.549), controlPoint2: NSPoint(x: 9.726, y: 8.996))
            path.curve(to: NSPoint(x: 8.838, y: 3.650), controlPoint1: NSPoint(x: 9.726, y: 6.609), controlPoint2: NSPoint(x: 8.838, y: 5.149))
            path.curve(to: NSPoint(x: 10.062, y: 2.052), controlPoint1: NSPoint(x: 8.838, y: 2.880), controlPoint2: NSPoint(x: 9.095, y: 2.052))
            path.curve(to: NSPoint(x: 14.836, y: 4.360), controlPoint1: NSPoint(x: 11.956, y: 2.052), controlPoint2: NSPoint(x: 12.547, y: 4.360))
            path.curve(to: NSPoint(x: 17.322, y: 1.578), controlPoint1: NSPoint(x: 16.296, y: 4.360), controlPoint2: NSPoint(x: 17.322, y: 3.275))
            path.curve(to: NSPoint(x: 15.980, y: 0.000), controlPoint1: NSPoint(x: 17.322, y: 0.552), controlPoint2: NSPoint(x: 16.730, y: 0.000))
            path.curve(to: NSPoint(x: 14.639, y: 1.322), controlPoint1: NSPoint(x: 15.231, y: 0.000), controlPoint2: NSPoint(x: 14.639, y: 0.592))
            path.curve(to: NSPoint(x: 16.276, y: 2.624), controlPoint1: NSPoint(x: 14.639, y: 2.131), controlPoint2: NSPoint(x: 15.349, y: 2.782))
            path.curve(to: NSPoint(x: 15.270, y: 3.255), controlPoint1: NSPoint(x: 16.079, y: 3.078), controlPoint2: NSPoint(x: 15.763, y: 3.255))
            path.curve(to: NSPoint(x: 10.062, y: 0.434), controlPoint1: NSPoint(x: 13.711, y: 3.255), controlPoint2: NSPoint(x: 12.607, y: 0.434))
            path.curve(to: NSPoint(x: 7.497, y: 2.920), controlPoint1: NSPoint(x: 8.681, y: 0.434), controlPoint2: NSPoint(x: 7.497, y: 1.144))
            path.curve(to: NSPoint(x: 8.404, y: 6.116), controlPoint1: NSPoint(x: 7.497, y: 3.906), controlPoint2: NSPoint(x: 8.030, y: 5.110))
            path.curve(to: NSPoint(x: 5.978, y: 5.642), controlPoint1: NSPoint(x: 7.793, y: 5.820), controlPoint2: NSPoint(x: 6.964, y: 5.642))
            path.curve(to: NSPoint(x: 0.000, y: 11.522), controlPoint1: NSPoint(x: 1.993, y: 5.642), controlPoint2: NSPoint(x: 0.000, y: 8.621))
            path.curve(to: NSPoint(x: 4.518, y: 16.000), controlPoint1: NSPoint(x: 0.000, y: 14.047), controlPoint2: NSPoint(x: 1.855, y: 16.000))
            path.close()
            NSColor.black.set()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
