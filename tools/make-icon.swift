import AppKit
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: S - 2*inset, height: S - 2*inset)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
ctx.saveGState()
let shadow = NSShadow(); shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.30); shadow.set()
NSColor.white.setFill(); path.fill()
ctx.restoreGState()
path.addClip()
NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1), NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 1)])!.draw(in: rect, angle: -90)
// two panes
let paneW = (rect.width - 3*56) / 2
for i in 0..<2 {
    let x = rect.minX + 56 + CGFloat(i) * (paneW + 56)
    let pane = NSBezierPath(roundedRect: CGRect(x: x, y: rect.minY + 70, width: paneW, height: rect.height - 140), xRadius: 40, yRadius: 40)
    NSColor.white.withAlphaComponent(0.07).setFill(); pane.fill()
    let rows: [(CGFloat, Int)] = [(0.78, 0), (0.55, 0), (0.86, i == 0 ? 1 : 2), (0.62, i == 0 ? 1 : 2), (0.70, 0), (0.48, 0)]
    for (r, (w, kind)) in rows.enumerated() {
        let y = rect.maxY - 150 - CGFloat(r) * 102
        let c: NSColor = kind == 1 ? NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)
                       : kind == 2 ? NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)
                       : NSColor.white.withAlphaComponent(0.38)
        if kind != 0 {
            c.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: CGRect(x: x + 14, y: y - 22, width: paneW - 28, height: 84), xRadius: 18, yRadius: 18).fill()
        }
        c.setFill()
        NSBezierPath(roundedRect: CGRect(x: x + 40, y: y, width: (paneW - 80) * w, height: 40), xRadius: 20, yRadius: 20).fill()
    }
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
