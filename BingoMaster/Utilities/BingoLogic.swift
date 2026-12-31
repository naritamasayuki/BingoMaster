import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI
import UIKit

struct BingoEvaluationResult: Equatable {
    let status: PlayerToHostPayload.PlayerStatus
    let bingoLineCount: Int
    let reachLineCount: Int
    let bingoCellIDs: Set<Int>
    let reachCellIDs: Set<Int>
}

enum BingoLogic {
    /// 縦5列・横5行・斜め2本の計12ラインのインデックス定義 (0〜24)
    static let allLines: [[Int]] = [
        // 横5行
        [0, 1, 2, 3, 4],
        [5, 6, 7, 8, 9],
        [10, 11, 12, 13, 14],
        [15, 16, 17, 18, 19],
        [20, 21, 22, 23, 24],
        // 縦5列
        [0, 5, 10, 15, 20],
        [1, 6, 11, 16, 21],
        [2, 7, 12, 17, 22],
        [3, 8, 13, 18, 23],
        [4, 9, 14, 19, 24],
        // 斜め2本
        [0, 6, 12, 18, 24],
        [4, 8, 12, 16, 20]
    ]

    static let columnRanges: [ClosedRange<Int>] = [
        1...15,
        16...30,
        31...45,
        46...60,
        61...75
    ]

    /// 5×5 のビンゴカード（25マス）を生成する
    /// - Col 0 (B): 1...15 から重複なし5個
    /// - Col 1 (I): 16...30 から重複なし5個
    /// - Col 2 (N): 31...45 から重複なし5個（中央 index = 12 は number = 0, isFree = true, isPunched = true）
    /// - Col 3 (G): 46...60 から重複なし5個
    /// - Col 4 (O): 61...75 から重複なし5個
    static func generateCard() -> [BingoCardCell] {
        // 各列ごとにシャッフルした5個の数字を用意
        let columnNumbers: [[Int]] = columnRanges.map { range in
            Array(range.shuffled().prefix(5))
        }

        var cells: [BingoCardCell] = []
        cells.reserveCapacity(25)

        for row in 0..<5 {
            for col in 0..<5 {
                let index = row * 5 + col
                if index == 12 {
                    cells.append(
                        BingoCardCell(
                            id: index,
                            number: 0,
                            isFree: true,
                            isDrawn: true,
                            isPunched: true
                        )
                    )
                } else {
                    let number = columnNumbers[col][row]
                    cells.append(
                        BingoCardCell(
                            id: index,
                            number: number,
                            isFree: false,
                            isDrawn: false,
                            isPunched: false
                        )
                    )
                }
            }
        }

        return cells
    }

    /// 印刷用PDFカードの通し番号ごとに決定論的なカードを生成するための乱数生成器（SplitMix64）
    struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed &+ 0x9E3779B97F4A7C15
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// イベント用シード値と通し番号から常に同じ5×5カード数字配列（25個）を生成する
    static func paperCardNumbers(eventSeed: UInt64, serial: Int) -> [Int] {
        var rng = SeededGenerator(seed: eventSeed ^ UInt64(truncatingIfNeeded: serial))
        let cols = columnRanges.map { Array($0.shuffled(using: &rng).prefix(5)) }
        return (0..<25).map { index in
            index == 12 ? 0 : cols[index % 5][index / 5]
        }
    }

    /// イベント用シード値と通し番号から印刷用ビンゴカードのセル配列を生成する
    static func generatePaperCard(eventSeed: UInt64, serial: Int) -> [BingoCardCell] {
        let numbers = paperCardNumbers(eventSeed: eventSeed, serial: serial)
        return numbers.enumerated().map { index, num in
            let isFree = index == 12
            return BingoCardCell(
                id: index,
                number: num,
                isFree: isFree,
                isDrawn: isFree,
                isPunched: isFree
            )
        }
    }

    /// 参加者の5×5カード数字配列（25個）が正規のBINGOルール（列ごとの範囲・重複なし・中央FREE）に適合しているか検証（改ざんカード防止）
    static func isValidCardNumbers(_ numbers: [Int]) -> Bool {
        guard numbers.count == 25 else { return false }
        var seenNumbers = Set<Int>()

        for index in 0..<25 {
            let col = index % 5
            let num = numbers[index]
            if index == 12 {
                if num != 0 { return false }
                continue
            }
            guard columnRanges[col].contains(num) else { return false }
            if seenNumbers.contains(num) { return false }
            seenNumbers.insert(num)
        }
        return true
    }

    /// 司会者側での検算用：参加者のロック済み25マス数字と「司会者が実際に引いた出目」を照合し、正当な穴あけ状態のみを反映した25マスを復元する
    static func reconstructVerifiedCells(
        cardNumbers: [Int],
        punchedIndices: Set<Int>,
        hostDrawnNumbers: [Int]
    ) -> [BingoCardCell] {
        guard cardNumbers.count == 25 else { return [] }
        let drawnSet = Set(hostDrawnNumbers)
        return cardNumbers.enumerated().map { index, num in
            let isFree = (index == 12 || num == 0)
            let isDrawn = isFree || drawnSet.contains(num)
            // 司会者がまだ引いていない数字は、万が一参加者が穴あけ申告してきても絶対に isPunched = false とする
            let isPunched = isFree || (isDrawn && punchedIndices.contains(index))
            return BingoCardCell(
                id: index,
                number: isFree ? 0 : num,
                isFree: isFree,
                isDrawn: isDrawn,
                isPunched: isPunched
            )
        }
    }

    /// 司会者側での理論値検算用：手動タップ忘れ・温存を含め、司会者が引いた出目をすべて開けた場合の25マスを復元する
    static func reconstructTheoreticalCells(
        cardNumbers: [Int],
        hostDrawnNumbers: [Int]
    ) -> [BingoCardCell] {
        guard cardNumbers.count == 25 else { return [] }
        let drawnSet = Set(hostDrawnNumbers)
        return cardNumbers.enumerated().map { index, num in
            let isFree = (index == 12 || num == 0)
            let isDrawn = isFree || drawnSet.contains(num)
            return BingoCardCell(
                id: index,
                number: isFree ? 0 : num,
                isFree: isFree,
                isDrawn: isDrawn,
                isPunched: isDrawn
            )
        }
    }

    /// 25マスの状態から縦・横・斜め12ラインを走査し、リーチ・ビンゴ判定を行う
    static func evaluate(cells: [BingoCardCell]) -> BingoEvaluationResult {
        guard cells.count == 25 else {
            return BingoEvaluationResult(
                status: .normal,
                bingoLineCount: 0,
                reachLineCount: 0,
                bingoCellIDs: [],
                reachCellIDs: []
            )
        }

        var bingoCount = 0
        var reachCount = 0
        var bingoIDs = Set<Int>()
        var reachIDs = Set<Int>()

        for line in allLines {
            let punchedInLine = line.filter { cells[$0].isPunched }
            if punchedInLine.count == 5 {
                bingoCount += 1
                bingoIDs.formUnion(line)
            } else if punchedInLine.count == 4 {
                reachCount += 1
                reachIDs.formUnion(line)
            }
        }

        let status: PlayerToHostPayload.PlayerStatus
        if bingoCount > 0 {
            status = .bingo
        } else if reachCount > 0 {
            status = .reach
        } else {
            status = .normal
        }

        return BingoEvaluationResult(
            status: status,
            bingoLineCount: bingoCount,
            reachLineCount: reachCount,
            bingoCellIDs: bingoIDs,
            reachCellIDs: reachIDs
        )
    }
}

/// アプリ未導入の参加者や Android ユーザー向けに、通し番号付きの印刷用ビンゴカード PDF（A4・1ページ2枚）を生成するユーティリティ
enum BingoCardPDFGenerator {
    private static let a4PageRect = CGRect(x: 0, y: 0, width: 595, height: 842)

    /// 指定枚数（1〜100枚）のユニークなビンゴカードを含む A4 PDF データを生成する
    /// `eventSeed` と `serialRange` を指定すると通し番号ごとに重複しない決定論的カードを生成する
    static func generatePDFData(
        cardCount: Int,
        eventTitle: String? = nil,
        showsAppFooter: Bool = true,
        eventSeed: UInt64? = nil,
        serialRange: ClosedRange<Int>? = nil
    ) -> Data {
        let safeCount = max(1, min(100, cardCount))
        let trimmedTitle = eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String
        if let trimmedTitle, !trimmedTitle.isEmpty {
            resolvedTitle = trimmedTitle
        } else {
            resolvedTitle = "BINGO MASTER"
        }
        var cards: [[BingoCardCell]] = []
        cards.reserveCapacity(safeCount)
        let resolvedSerialStart = serialRange?.lowerBound ?? 1

        if let eventSeed {
            let range = serialRange ?? (1...safeCount)
            for serial in range {
                cards.append(BingoLogic.generatePaperCard(eventSeed: eventSeed, serial: serial))
            }
        } else {
            var seenSignatures = Set<[Int]>()
            var guardCounter = 0
            while cards.count < safeCount && guardCounter < safeCount * 10 {
                guardCounter += 1
                let candidate = BingoLogic.generateCard()
                let signature = candidate.map { $0.number }
                if seenSignatures.insert(signature).inserted {
                    cards.append(candidate)
                }
            }
        }

        let format = UIGraphicsPDFRendererFormat()
        let renderer = UIGraphicsPDFRenderer(bounds: a4PageRect, format: format)

        return renderer.pdfData { context in
            let marginX: CGFloat = 44
            let marginY: CGFloat = 32
            let gapY: CGFloat = 24
            let cardWidth = a4PageRect.width - (marginX * 2)
            let cardHeight = (a4PageRect.height - (marginY * 2) - gapY) / 2

            for pageStart in stride(from: 0, to: cards.count, by: 2) {
                context.beginPage()
                let cgContext = context.cgContext

                let topRect = CGRect(x: marginX, y: marginY, width: cardWidth, height: cardHeight)
                drawCard(
                    cards[pageStart],
                    serialNumber: resolvedSerialStart + pageStart,
                    titleText: resolvedTitle,
                    showsAppFooter: showsAppFooter,
                    in: topRect,
                    context: cgContext
                )

                if pageStart + 1 < cards.count {
                    // 切り取り用の点線ガイド
                    let cutY = marginY + cardHeight + (gapY / 2)
                    cgContext.saveGState()
                    cgContext.setStrokeColor(UIColor.systemGray3.cgColor)
                    cgContext.setLineWidth(1)
                    cgContext.setLineDash(phase: 0, lengths: [6, 4])
                    cgContext.move(to: CGPoint(x: 20, y: cutY))
                    cgContext.addLine(to: CGPoint(x: a4PageRect.width - 20, y: cutY))
                    cgContext.strokePath()
                    cgContext.restoreGState()

                    let bottomRect = CGRect(
                        x: marginX,
                        y: marginY + cardHeight + gapY,
                        width: cardWidth,
                        height: cardHeight
                    )
                    drawCard(
                        cards[pageStart + 1],
                        serialNumber: resolvedSerialStart + pageStart + 1,
                        titleText: resolvedTitle,
                        showsAppFooter: showsAppFooter,
                        in: bottomRect,
                        context: cgContext
                    )
                }
            }
        }
    }

    /// 共有・AirPrint 用に一時ファイルへ PDF を書き出す
    static func writeTemporaryPDF(
        cardCount: Int,
        eventTitle: String? = nil,
        showsAppFooter: Bool = true,
        eventSeed: UInt64? = nil,
        serialRange: ClosedRange<Int>? = nil
    ) -> URL? {
        let safeCount = max(1, min(100, cardCount))
        let data = generatePDFData(
            cardCount: safeCount,
            eventTitle: eventTitle,
            showsAppFooter: showsAppFooter,
            eventSeed: eventSeed,
            serialRange: serialRange
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BingoMaster_Cards_\(safeCount).pdf")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            BingoLogger.logError(
                BingoLogger.storage,
                context: "印刷用ビンゴカードPDFの一時書き出しに失敗しました",
                error: error
            )
            return nil
        }
    }

    private static func drawCard(
        _ cells: [BingoCardCell],
        serialNumber: Int,
        titleText: String,
        showsAppFooter: Bool,
        in rect: CGRect,
        context: CGContext
    ) {
        // 外枠
        let borderPath = UIBezierPath(roundedRect: rect, cornerRadius: 12)
        UIColor.white.setFill()
        borderPath.fill()
        UIColor.systemGray2.setStroke()
        borderPath.lineWidth = 1.5
        borderPath.stroke()

        // タイトル＆通し番号
        let titleRect = CGRect(x: rect.minX + 16, y: rect.minY + 10, width: rect.width - 100, height: 22)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 14, weight: .black),
            .foregroundColor: UIColor.label
        ]
        titleText.draw(in: titleRect, withAttributes: titleAttrs)

        let serialRect = CGRect(x: rect.maxX - 96, y: rect.minY + 10, width: 80, height: 22)
        let serialText = String(format: "No. %03d", serialNumber)
        let serialParagraph = NSMutableParagraphStyle()
        serialParagraph.alignment = .right
        let serialAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold),
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: serialParagraph
        ]
        serialText.draw(in: serialRect, withAttributes: serialAttrs)

        // 5×5 グリッド領域（横幅 cellSize*5 で厳密に中央揃え）
        let gridTop = rect.minY + 36
        let footerSpace: CGFloat = showsAppFooter ? 34 : 10
        let availableHeight = rect.height - 36 - footerSpace - 8
        let headerHeight: CGFloat = min(38, availableHeight * 0.14)
        let cellSize = min((rect.width - 32) / 5.0, (availableHeight - headerHeight) / 5.0)
        let gridWidth = cellSize * 5.0
        let gridOriginX = rect.midX - (gridWidth / 2.0)

        let columnHeaders = BingoColumn.allCases.map { $0.rawValue }
        let columnColors = BingoColumn.allCases.map { UIColor($0.color) }

        let centerParagraph = NSMutableParagraphStyle()
        centerParagraph.alignment = .center

        for col in 0..<5 {
            let headerRect = CGRect(
                x: gridOriginX + CGFloat(col) * cellSize,
                y: gridTop,
                width: cellSize,
                height: headerHeight
            )
            columnColors[col].setFill()
            UIBezierPath(rect: headerRect).fill()

            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 18, weight: .black),
                .foregroundColor: UIColor.white,
                .paragraphStyle: centerParagraph
            ]
            let textY = headerRect.midY - 11
            columnHeaders[col].draw(
                in: CGRect(x: headerRect.minX, y: textY, width: headerRect.width, height: 24),
                withAttributes: headerAttrs
            )
        }

        // 25マスの描画
        for row in 0..<5 {
            for col in 0..<5 {
                let index = row * 5 + col
                guard cells.indices.contains(index) else { continue }
                let cell = cells[index]
                let cellRect = CGRect(
                    x: gridOriginX + CGFloat(col) * cellSize,
                    y: gridTop + headerHeight + CGFloat(row) * cellSize,
                    width: cellSize,
                    height: cellSize
                )

                if cell.isFree {
                    UIColor.systemYellow.withAlphaComponent(0.28).setFill()
                    UIBezierPath(rect: cellRect).fill()
                }

                context.setStrokeColor(UIColor.systemGray3.cgColor)
                context.setLineWidth(1.0)
                context.stroke(cellRect)

                let text = cell.isFree ? "FREE" : "\(cell.number)"
                let fontSize: CGFloat = cell.isFree ? 14 : 22
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: cell.isFree ? UIColor.systemOrange : UIColor.black,
                    .paragraphStyle: centerParagraph
                ]
                let verticalOffset: CGFloat = cell.isFree ? 9 : 13
                text.draw(
                    in: CGRect(x: cellRect.minX, y: cellRect.midY - verticalOffset, width: cellRect.width, height: 28),
                    withAttributes: attrs
                )
            }
        }

        // フッター（紙カードからアプリへのインストール導線：QRコード＋アプリ検索名）
        if showsAppFooter {
            let footerY = rect.maxY - 32
            if let qrImage = makeAppStoreQRImage() {
                let qrRect = CGRect(x: rect.minX + 14, y: footerY - 2, width: 26, height: 26)
                qrImage.draw(in: qrRect)
            }
            let footerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: UIColor.secondaryLabel
            ]
            let footerText = "無料iPhoneアプリ「ビンゴマスター」で検索 ｜ 次回の幹事もスマホ1台で簡単進行"
            footerText.draw(
                in: CGRect(x: rect.minX + 46, y: footerY + 5, width: rect.width - 60, height: 18),
                withAttributes: footerAttrs
            )
        }
    }

    private static func makeAppStoreQRImage() -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(AppConfig.appStoreURL.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let ciContext = CIContext()
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
