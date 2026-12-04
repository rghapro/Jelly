import SwiftUI
import WebKit
import PencilKit
import JellyChartKit

struct MusicXmlStageContainer: View {
    @ObservedObject var clock: JellyTransportClock
    let chartKey: String
    let legacyFallbackSongId: UUID
    let musicXmlData: Data
    let chart: SongChart
    let resolvedSections: [ResolvedChartSection]
    let transposeSemitones: Int
    let darkTheme: Bool
    let zoomScale: Double
    let activeSectionId: UUID?
    let manualScrollTarget: UUID?
    let showAnnotations: Bool
    let isEditingInk: Bool
    let onClearManualScroll: () -> Void

    var body: some View {
        MusicXmlChartView(
            chartKey: chartKey,
            legacyFallbackSongId: legacyFallbackSongId,
            musicXmlData: musicXmlData,
            chart: chart,
            resolvedSections: resolvedSections,
            transposeSemitones: transposeSemitones,
            darkTheme: darkTheme,
            zoomScale: zoomScale,
            activeSectionId: activeSectionId,
            isPlaying: clock.isPlaying,
            sectionBar: clock.sectionBar,
            manualScrollTarget: manualScrollTarget,
            showAnnotations: showAnnotations,
            isEditingInk: isEditingInk,
            onClearManualScroll: onClearManualScroll
        )
    }
}

struct MusicXmlChartView: UIViewRepresentable {
    let chartKey: String
    let legacyFallbackSongId: UUID
    let musicXmlData: Data
    let chart: SongChart
    let resolvedSections: [ResolvedChartSection]
    let transposeSemitones: Int
    let darkTheme: Bool
    let zoomScale: Double
    let activeSectionId: UUID?
    let isPlaying: Bool
    let sectionBar: Int
    let manualScrollTarget: UUID?
    let showAnnotations: Bool
    let isEditingInk: Bool
    let onClearManualScroll: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(drawingKey: chartKey)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = darkTheme ? .black : UIColor(white: 0.97, alpha: 1.0)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.navigationDelegate = context.coordinator

        let canvas = PKCanvasView(frame: webView.scrollView.bounds)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .default
        canvas.delegate = context.coordinator
        canvas.isHidden = !showAnnotations
        canvas.isUserInteractionEnabled = showAnnotations && isEditingInk

        context.coordinator.isReloadingCanvas = true
        if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: chartKey, legacyFallbackSongId: legacyFallbackSongId),
           let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }
        context.coordinator.isReloadingCanvas = false

        webView.scrollView.addSubview(canvas)
        context.coordinator.canvasView = canvas
        context.coordinator.contentSizeObservation = webView.scrollView.observe(\.contentSize, options: [.initial, .new]) { [weak webView, weak coord = context.coordinator] scrollView, _ in
            guard let webView, let canvas = coord?.canvasView else { return }
            let targetWidth = max(webView.scrollView.bounds.width, scrollView.contentSize.width)
            let targetHeight = max(webView.scrollView.bounds.height, scrollView.contentSize.height)
            let targetFrame = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
            if canvas.frame != targetFrame {
                canvas.frame = targetFrame
            }
        }

        let baseURL = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        webView.loadHTMLString(Self.htmlTemplate, baseURL: baseURL)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let bgColor: UIColor = darkTheme ? .black : UIColor(white: 0.97, alpha: 1.0)
        webView.backgroundColor = bgColor
        webView.scrollView.backgroundColor = bgColor

        let coord = context.coordinator
        if let canvas = coord.canvasView {
            if coord.drawingKey != chartKey {
                coord.drawingKey = chartKey
                coord.isReloadingCanvas = true
                if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: chartKey, legacyFallbackSongId: legacyFallbackSongId),
                   let drawing = try? PKDrawing(data: data) {
                    canvas.drawing = drawing
                } else {
                    canvas.drawing = PKDrawing()
                }
                coord.isReloadingCanvas = false
            }
            let editingEnabled = showAnnotations && isEditingInk
            canvas.isHidden = !showAnnotations
            canvas.isUserInteractionEnabled = editingEnabled
            webView.scrollView.isScrollEnabled = !(editingEnabled && !UIPencilInteraction.prefersPencilOnlyDrawing)
            coord.toolPicker.setVisible(editingEnabled, forFirstResponder: canvas)
            coord.toolPicker.addObserver(canvas)
            if editingEnabled {
                if !canvas.isFirstResponder {
                    canvas.becomeFirstResponder()
                }
            } else if canvas.isFirstResponder {
                canvas.resignFirstResponder()
            }
        }
        let hiddenIdsJson = Self.encodeJSON(chart.hiddenPartIds)
        let cutMeasuresJson = Self.encodeJSON(chart.cutMeasures)

        if coord.loadedChartKey != chartKey || coord.loadedRevisionHash != chart.revisionHash {
            coord.loadedChartKey = chartKey
            coord.loadedRevisionHash = chart.revisionHash
            coord.lastTranspose = transposeSemitones
            coord.lastDarkTheme = darkTheme
            coord.lastZoomScale = zoomScale
            coord.lastHighlightSignature = ""

            let base64Xml = musicXmlData.base64EncodedString()
            let js = "window.jellyLoadScore(\(Self.jsStringLiteral(base64Xml)), \(transposeSemitones), \(darkTheme ? "true" : "false"), \(zoomScale), \(hiddenIdsJson), \(cutMeasuresJson));"
            coord.enqueueOrRun(js, on: webView)
        } else if coord.lastTranspose != transposeSemitones ||
                    coord.lastDarkTheme != darkTheme ||
                    abs(coord.lastZoomScale - zoomScale) > 0.01 {
            coord.lastTranspose = transposeSemitones
            coord.lastDarkTheme = darkTheme
            coord.lastZoomScale = zoomScale

            let js = "window.jellyUpdateOptions(\(transposeSemitones), \(darkTheme ? "true" : "false"), \(zoomScale));"
            coord.enqueueOrRun(js, on: webView)
        }

        // Active section + live measure highlight
        let range = activeSectionId.flatMap { resolveMeasureRange(forSectionId: $0) }
        let sStart = range?.start ?? 0
        let sEnd = range?.end ?? 0
        let liveMeasure: Int = {
            guard let range, isPlaying, sectionBar > 0 else { return 0 }
            return min(range.end, range.start + (sectionBar - 1))
        }()
        let highlightSig = "\(sStart):\(sEnd):\(liveMeasure):\(darkTheme)"
        if coord.lastHighlightSignature != highlightSig {
            coord.lastHighlightSignature = highlightSig
            let js = "window.jellyUpdateHighlights(\(sStart), \(sEnd), \(liveMeasure), \(darkTheme ? "true" : "false"));"
            coord.enqueueOrRun(js, on: webView)
        }

        let targetSectionId = manualScrollTarget ?? activeSectionId
        if let targetSectionId, coord.lastScrolledSectionId != targetSectionId || manualScrollTarget != nil {
            coord.lastScrolledSectionId = targetSectionId
            if let range = resolveMeasureRange(forSectionId: targetSectionId) {
                let js = "window.jellyScrollToMeasure(\(range.start));"
                coord.enqueueOrRun(js, on: webView)
            }
            if manualScrollTarget != nil {
                DispatchQueue.main.async {
                    onClearManualScroll()
                }
            }
        }
    }

    private func resolveMeasureRange(forSectionId sectionId: UUID) -> (start: Int, end: Int)? {
        let anchors = chart.musicXmlSectionAnchors
        guard !anchors.isEmpty else { return nil }

        let anchor: MusicXmlSectionAnchor? = {
            if let direct = anchors.first(where: { $0.arrangementSectionId == sectionId }) {
                return direct
            }
            if let resolved = resolvedSections.first(where: { $0.arrangementSection.id == sectionId }) {
                let name = resolved.arrangementSection.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return anchors.first(where: {
                    $0.arrangementSectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(name) == .orderedSame
                })
            }
            return nil
        }()

        guard let anchor else { return nil }
        let start = max(1, anchor.startMeasure)
        if let explicitEnd = anchor.endMeasure, explicitEnd >= start {
            return (start, explicitEnd)
        }
        let nextStart = anchors
            .map(\.startMeasure)
            .filter { $0 > start }
            .min()
        let inferredEnd = nextStart.map { max(start, $0 - 1) } ?? start
        return (start, inferredEnd)
    }

    private static func jsStringLiteral(_ str: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [str])
        if let data, let arrStr = String(data: data, encoding: .utf8), arrStr.count >= 2 {
            return String(arrStr.dropFirst().dropLast())
        }
        return "\"\""
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    final class Coordinator: NSObject, WKNavigationDelegate, PKCanvasViewDelegate {
        var isPageReady = false
        var pendingScripts: [String] = []
        var loadedChartKey: String? = nil
        var loadedRevisionHash: String? = nil
        var lastTranspose: Int = 0
        var lastDarkTheme: Bool = true
        var lastZoomScale: Double = 1.0
        var lastHighlightSignature: String = ""
        var lastScrolledSectionId: UUID? = nil
        var drawingKey: String
        var canvasView: PKCanvasView?
        var contentSizeObservation: NSKeyValueObservation?
        var isReloadingCanvas = false
        let toolPicker = PKToolPicker()

        init(drawingKey: String) {
            self.drawingKey = drawingKey
        }

        deinit {
            contentSizeObservation?.invalidate()
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isReloadingCanvas else { return }
            let data = canvasView.drawing.dataRepresentation()
            let key = drawingKey
            Task { @MainActor in
                OfflineChartStore.shared.saveDrawingData(data, forDrawingKey: key)
            }
        }

        func enqueueOrRun(_ script: String, on webView: WKWebView) {
            if isPageReady {
                webView.evaluateJavaScript(script, completionHandler: nil)
            } else {
                pendingScripts.append(script)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isPageReady = true
            let scripts = pendingScripts
            pendingScripts.removeAll()
            for script in scripts {
                webView.evaluateJavaScript(script, completionHandler: nil)
            }
        }
    }

    private static let htmlTemplate: String = """
    <!DOCTYPE html>
    <html>
    <head>
      <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
      <style>
        html, body {
          margin: 0;
          padding: 0;
          background: #000000;
          color: #FFFFFF;
          font-family: -apple-system, BlinkMacSystemFont, sans-serif;
          overflow-x: hidden;
        }
        #stage-wrapper {
          position: relative;
          width: 100%;
        }
        #score-container {
          position: relative;
          width: 100%;
          padding: 12px 10px 64px 10px;
          box-sizing: border-box;
          z-index: 1;
        }
        #highlight-layer {
          position: absolute;
          top: 0;
          left: 0;
          width: 100%;
          height: 100%;
          pointer-events: none;
          z-index: 2;
        }
        .jelly-sec-hl {
          position: absolute;
          border-radius: 4px;
          background: rgba(41, 182, 246, 0.13);
        }
        .jelly-bar-hl {
          position: absolute;
          border-radius: 5px;
          background: rgba(41, 182, 246, 0.24);
          border: 2px solid #29B6F6;
          box-sizing: border-box;
        }
        #status {
          padding: 24px;
          text-align: center;
          color: #888888;
          font-size: 15px;
        }
      </style>
      <script src="opensheetmusicdisplay.min.js"></script>
    </head>
    <body>
      <div id="status">Loading sheet music…</div>
      <div id="stage-wrapper">
        <div id="score-container"></div>
        <div id="highlight-layer"></div>
      </div>
      <script>
        let osmd = null;
        let currentBase64 = null;
        let currentHiddenParts = [];
        let currentCutMeasures = [];
        let currentDark = true;
        let lastHighlight = { start: 0, end: 0, live: 0, dark: true };

        function decodeBase64Utf8(b64) {
          const binary = atob(b64);
          const bytes = new Uint8Array(binary.length);
          for (let i = 0; i < binary.length; i++) {
            bytes[i] = binary.charCodeAt(i);
          }
          return new TextDecoder('utf-8').decode(bytes);
        }

        function applyTheme(dark) {
          currentDark = dark;
          document.documentElement.style.background = dark ? '#000000' : '#f7f7f7';
          document.body.style.background = dark ? '#000000' : '#f7f7f7';
          document.body.style.color = dark ? '#ffffff' : '#111111';
          if (!osmd) return;
          const fg = dark ? '#f4f4f6' : '#111111';
          osmd.setOptions({
            darkMode: dark,
            defaultColorMusic: fg,
            defaultColorLabel: fg,
            defaultColorTitle: fg,
            defaultColorChordName: dark ? '#fcc747' : '#c26105',
            pageBackgroundColor: dark ? '#000000' : '#f7f7f7',
          });
        }

        function renderHighlights() {
          const layer = document.getElementById('highlight-layer');
          const container = document.getElementById('score-container');
          layer.innerHTML = '';
          if (!osmd || !osmd.graphic || !osmd.graphic.MeasureList) return;
          const sStart = lastHighlight.start || 0;
          const sEnd = lastHighlight.end || 0;
          const liveM = lastHighlight.live || 0;
          if (sStart <= 0 && liveM <= 0) return;

          const pxPerUnit = 10.0 * (osmd.zoom || 1.0);
          const style = window.getComputedStyle(container);
          const padLeft = parseFloat(style.paddingLeft) || 0;
          const padTop = parseFloat(style.paddingTop) || 0;
          const list = osmd.graphic.MeasureList;

          for (let i = 0; i < list.length; i++) {
            const staffGroup = list[i];
            if (!staffGroup || !staffGroup[0]) continue;
            let topMeasure = null;
            let minY = Infinity;
            let maxY = -Infinity;
            let minX = Infinity;
            let maxX = -Infinity;
            let mNum = i + 1;

            for (let s = 0; s < staffGroup.length; s++) {
              const gm = staffGroup[s];
              if (!gm || !gm.PositionAndShape) continue;
              if (s === 0 && typeof gm.MeasureNumber === 'number') {
                mNum = gm.MeasureNumber;
              }
              const pos = gm.PositionAndShape.AbsolutePosition;
              const size = gm.PositionAndShape.Size;
              minX = Math.min(minX, pos.x);
              minY = Math.min(minY, pos.y);
              maxX = Math.max(maxX, pos.x + size.width);
              maxY = Math.max(maxY, pos.y + size.height);
            }
            if (!isFinite(minX) || !isFinite(minY)) continue;

            const inSection = (sStart > 0 && sEnd >= sStart && mNum >= sStart && mNum <= sEnd);
            const isLive = (liveM > 0 && mNum === liveM);
            if (!inSection && !isLive) continue;

            const div = document.createElement('div');
            div.className = isLive ? 'jelly-bar-hl' : 'jelly-sec-hl';
            const leftPx = padLeft + (minX * pxPerUnit) - 2;
            const topPx = padTop + (minY * pxPerUnit) - 4;
            const widthPx = Math.max(12, (maxX - minX) * pxPerUnit + 4);
            const heightPx = Math.max(24, (maxY - minY) * pxPerUnit + 8);
            div.style.left = leftPx + 'px';
            div.style.top = topPx + 'px';
            div.style.width = widthPx + 'px';
            div.style.height = heightPx + 'px';
            layer.appendChild(div);

            if (isLive) {
              const viewTop = window.scrollY;
              const viewBottom = viewTop + window.innerHeight;
              if (topPx < viewTop + 20 || (topPx + heightPx) > viewBottom - 40) {
                window.scrollTo({ top: Math.max(0, topPx - 36), behavior: 'smooth' });
              }
            }
          }
        }

        async function windowLoadInternal(b64, transpose, dark, zoom, hiddenParts, cutMeasures) {
          const statusEl = document.getElementById('status');
          const container = document.getElementById('score-container');
          try {
            if (typeof opensheetmusicdisplay === 'undefined') {
              statusEl.textContent = 'Sheet music engine unavailable.';
              return;
            }
            statusEl.style.display = 'block';
            statusEl.textContent = 'Rendering sheet music…';
            container.innerHTML = '';
            document.getElementById('highlight-layer').innerHTML = '';

            osmd = new opensheetmusicdisplay.OpenSheetMusicDisplay(container, {
              autoResize: true,
              backend: 'svg',
              drawingParameters: 'compacttight',
              drawTitle: true,
              drawSubtitle: true,
              drawComposer: false,
              drawPartNames: true,
              drawMeasureNumbers: true,
              drawCredits: false,
              followCursor: false,
            });
            if (opensheetmusicdisplay.TransposeCalculator) {
              osmd.TransposeCalculator = new opensheetmusicdisplay.TransposeCalculator();
            }
            applyTheme(dark);

            const xmlText = decodeBase64Utf8(b64);
            await osmd.load(xmlText);

            if (osmd.Sheet) {
              osmd.Sheet.Transpose = transpose || 0;
              if (Array.isArray(hiddenParts) && hiddenParts.length > 0 && Array.isArray(osmd.Sheet.Parts)) {
                for (const p of osmd.Sheet.Parts) {
                  if (hiddenParts.includes(p.IdString)) {
                    p.Visible = false;
                  }
                }
              }
            }
            osmd.zoom = zoom || 1.0;
            osmd.updateGraphic();
            osmd.render();
            statusEl.style.display = 'none';
            renderHighlights();
          } catch (e) {
            statusEl.style.display = 'block';
            statusEl.textContent = 'Could not render MusicXML: ' + (e && e.message ? e.message : e);
          }
        }

        window.jellyLoadScore = function(b64, transpose, dark, zoom, hiddenParts, cutMeasures) {
          currentBase64 = b64;
          currentHiddenParts = hiddenParts || [];
          currentCutMeasures = cutMeasures || [];
          windowLoadInternal(b64, transpose, dark, zoom, currentHiddenParts, currentCutMeasures);
        };

        window.jellyUpdateOptions = function(transpose, dark, zoom) {
          if (!osmd) return;
          try {
            applyTheme(dark);
            if (osmd.Sheet) {
              osmd.Sheet.Transpose = transpose || 0;
            }
            osmd.zoom = zoom || 1.0;
            osmd.updateGraphic();
            osmd.render();
            renderHighlights();
          } catch (e) {}
        };

        window.jellyUpdateHighlights = function(sectionStart, sectionEnd, liveMeasure, dark) {
          lastHighlight = { start: sectionStart || 0, end: sectionEnd || 0, live: liveMeasure || 0, dark: !!dark };
          renderHighlights();
        };

        window.jellyScrollToMeasure = function(measureNumber) {
          if (!osmd || !osmd.graphic || !osmd.graphic.MeasureList) return;
          const targetIdx = Math.max(0, measureNumber - 1);
          const list = osmd.graphic.MeasureList;
          let row = null;
          for (let i = 0; i < list.length; i++) {
            const staffGroup = list[i];
            if (!staffGroup || !staffGroup[0]) continue;
            const m = staffGroup[0];
            if (m.MeasureNumber === measureNumber || i === targetIdx) {
              row = m;
              if (m.MeasureNumber === measureNumber) break;
            }
          }
          if (!row || !row.PositionAndShape) return;
          const yUnits = row.PositionAndShape.AbsolutePosition.y;
          const pxPerUnit = 10.0 * (osmd.zoom || 1.0);
          const targetY = Math.max(0, (yUnits * pxPerUnit) - 28);
          window.scrollTo({ top: targetY, behavior: 'smooth' });
        };
      </script>
    </body>
    </html>
    """
}
