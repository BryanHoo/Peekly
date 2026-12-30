import CoreGraphics
import Foundation
import MSnipCore

func testImageProperties() {
    // 480e36a、36c1aa2：同一个非对称图案生成不同行距和通道序，独立检查 RGB 与色域。
    for space in [ColorSpaces.sRGB, CGColorSpace(name: CGColorSpace.displayP3)!] {
        for w in [1, 7, 16, 33] {
            let h = 5
            func raster(bgra: Bool = false, pad: Int = 0, alpha: UInt8 = 255, shift: Int = 0, change: Int? = nil) -> CGImage {
                var bytes = Data()
                for y in 0..<h {
                    for x in 0..<w {
                        let r = UInt8(x == change ? 180 : x + 1), g = UInt8(y + 10 - shift)
                        bytes.append(contentsOf: bgra ? [88, g, r, alpha] : [r, g, 88, alpha])
                    }
                    bytes.append(Data(repeating: 99, count: pad))
                }
                let info = bgra ? CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                                : CGImageAlphaInfo.premultipliedLast.rawValue
                return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4 + pad,
                               space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: bytes as CFData)!,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            }
            let image = raster(pad: 12), a = PixelSampler(cgImage: image)
            for dy in -2...2 {
                let rows = max(0, -dy)..<min(h, h - dy)
                for b in [raster(shift: dy), raster(bgra: true, pad: 4, shift: dy), raster(alpha: 192, shift: dy),
                          raster(shift: dy, change: 0), raster(shift: dy, change: w - 1), raster()] {
                    let other = PixelSampler(cgImage: b)
                    for xs in [0..<w, 0..<1, (w / 2)..<w] {
                        let expected = rows.allSatisfy { y in
                            xs.allSatisfy { x in a.sampleRGB(px: x, py: y) == other.sampleRGB(px: x, py: y + dy) }
                        }
                        check(a.matchesPixels(of: other, dy: dy, rows: rows, columns: xs) == expected,
                              "行比较与逐点不符 w=\(w) dy=\(dy) xs=\(xs) 行距=\(b.bytesPerRow) 格式=\(b.bitmapInfo)")
                    }
                }
            }
            for dy in [Int.min, -1, 1, Int.max] {
                check(!a.matchesPixels(of: a, dy: dy, rows: 0..<h, columns: 0..<w), "越界位移不能作为重叠证据 \(dy)")
            }
            for xs in [-1..<w, 0..<0, 0..<(w + 1)] {
                check(!a.matchesPixels(of: a, dy: 0, rows: 0..<h, columns: xs), "非法列范围不能通过核验 \(xs)")
            }

            let cw = ImageTransform.rotateClockwise90(image)!
            let flip = ImageTransform.flipHorizontal(image)!
            let copied = ImageTransform.detachedCopy(image)
            let back = ImageTransform.rotateCounterClockwise90(cw)!
            let mirror = ImageTransform.flipHorizontal(flip)!
            for output in [cw, flip, copied, back, mirror] {
                check(output.colorSpace?.name == space.name, "变换应保留原色域 \(space)")
            }
            let rot = PixelSampler(cgImage: cw), reflected = PixelSampler(cgImage: flip)
            for y in 0..<h {
                for x in 0..<w {
                    let expected = (x + 1, y + 10, 88)
                    check(rot.sampleRGB(px: h - 1 - y, py: x) == expected && reflected.sampleRGB(px: w - 1 - x, py: y) == expected,
                          "旋转、镜像的物理像素不符 \(x),\(y) w=\(w)")
                }
            }
            check(equalPixels(image, copied) && equalPixels(image, back) && equalPixels(image, mirror), "变换往返应无损 w=\(w)")
        }
    }
}

func testGeometryProperties() {
    // 分别平移到主屏左边、上方和下方，指针与窗口在同一坐标系，结果应不依赖坐标原点。
    for origin in [CGPoint.zero, CGPoint(x: -1440, y: 0), CGPoint(x: 0, y: 900), CGPoint(x: 0, y: -900)] {
        let screen = CGRect(origin: origin, size: CGSize(width: 1440, height: 900))
        let point = CGPoint(x: screen.midX, y: screen.maxY)
        let bar = CGRect(x: screen.midX - 150, y: screen.maxY - 200, width: 300, height: 100)
        let safe = ShelfTriggerGeometry.safeKeepRect(panelFrame: bar, screenFrame: screen)
        check(safe.contains(point) && safe.contains(bar), "暂存架与屏幕顶部之间不能断开 \(origin)")
        for drag in [false, true] {
            check(ShelfTriggerGeometry.hitsTopCenterTrigger(point: point, screenFrame: screen, isDragging: drag),
                  "屏幕顶部边界必须命中 \(origin)")
        }
        for inset in [0, 4, 8] {
            let p = CGPoint(x: bar.minX - CGFloat(inset), y: bar.midY)
            check(PinResizeEdge.hitTest(point: p, in: bar, outerSlop: 9) == .left, "左边缘含外发光 \(p)")
            check(PinResizeEdge.hitTest(point: p, in: bar, outerSlop: 9, cornerRadiusRatio: 0.8) == .left, "圆角直边 \(p)")
            let proposed = CGPoint(x: screen.minX + CGFloat(inset), y: bar.minY - bar.height - CGFloat(inset))
            let snapped = ImageTransform.snapPinOrigin(proposed, size: bar.size, siblingFrames: [bar], visibleBounds: screen)
            check(snapped == CGPoint(x: screen.minX, y: bar.minY - bar.height), "贴图两轴应独立吸附 \(proposed)")
        }
        for edge in [bar, screen] {
            let hover = PinHoverGeometry.hoverBarFrame(anchoringTo: edge, barSize: CGSize(width: 160, height: 30), visibleBounds: screen)
            check(screen.contains(hover) && PinHoverGeometry.containsPointInclusive(hover, CGPoint(x: hover.maxX, y: hover.maxY)),
                  "贴图操作条应可见，右上边界可命中 \(origin)")
        }
        let target = bar.insetBy(dx: 12, dy: 12)
        let center = CGPoint(x: bar.midX, y: bar.midY)
        for d in stride(from: 1, through: 30, by: 3) {
            let stale = CGPoint(x: center.x + CGFloat(d), y: center.y)
            check(AutoSnapPolicy.clickTarget(preview: bar, at: center, confirmedAt: stale, manualAnchor: nil) == nil &&
                  !AutoSnapPolicy.refinedResultMayApply(target: bar, queryPoint: stale, livePoint: center, current: target),
                  "不能采用扫过的旧目标或退回较大框 \(d)")
            let jitter = target.offsetBy(dx: CGFloat(d % 3), dy: 0)
            check(AutoSnapHierarchy([jitter]).stabilizingBoundary(keeping: target, at: center).preferredRect == target,
                  "控件内微移不能让高亮边界跳动 \(d)")
        }
        for i in 0...16 {
            let frame = SnapGlide.frame(from: bar, to: target, progress: Double(i) / 16)
            check(bar.contains(frame) && frame.contains(target) && (i < 16 || frame == target), "高亮不能越过端点 \(i)")
        }
    }

    for w in [1, 20, 640, 4096] {
        for h in [1, 359, 1080] {
            let content = CGSize(width: w, height: h)
            let box = CGSize(width: 403, height: 271)
            for upscale in [false, true] {
                let r = Geometry.aspectFitUnitRect(content: content, container: box, allowUpscale: upscale)
                check(abs(r.midX - 0.5) < 1e-9 && abs(r.midY - 0.5) < 1e-9 &&
                      abs(r.width * box.width / content.width - r.height * box.height / content.height) < 1e-9 &&
                      (upscale || r.width * box.width <= content.width + 1e-9), "实况文本与原图比例必须一致 \(content)")
            }
        }
    }
}
