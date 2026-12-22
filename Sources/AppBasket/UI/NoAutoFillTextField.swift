import AppKit
import SwiftUI

/// Custom `NSSearchFieldCell` that strips native bezel/search/cancel chrome,
/// vertically centers text cleanly, and keeps the field editor strictly transparent
/// without triggering macOS `SafariPlatformSupport` (`SPRoundedWindow`) AutoFill popups.
private final class TransparentSearchFieldCell: NSSearchFieldCell {
    var customInsertionPointColor: NSColor? = nil

    override init(textCell string: String) {
        super.init(textCell: string)
        configure()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isEditable = true
        isSelectable = true
        isEnabled = true
        isBezeled = false
        isBordered = false
        drawsBackground = false
        backgroundColor = .clear
        focusRingType = .none
        usesSingleLineMode = true
        isScrollable = true
        wraps = false
        lineBreakMode = .byClipping
        searchButtonCell = nil
        cancelButtonCell = nil
        sendsWholeSearchString = true
        sendsSearchStringImmediately = false
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    private func verticallyCenteredRect(forBounds rect: NSRect) -> NSRect {
        let resolvedFont = font ?? NSFont.systemFont(ofSize: 15)
        let lineHeight = ceil(resolvedFont.ascender - resolvedFont.descender + resolvedFont.leading + 2.0)
        let targetH = min(rect.height, max(1, lineHeight))
        let yOffset = floor((rect.height - targetH) * 0.5)
        return NSRect(x: rect.origin.x, y: rect.origin.y + yOffset, width: rect.width, height: targetH)
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        verticallyCenteredRect(forBounds: rect)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        verticallyCenteredRect(forBounds: rect)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        verticallyCenteredRect(forBounds: rect)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        // Skip NSSearchFieldCell's native bezel/Liquid Glass capsule drawing completely
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        super.edit(
            withFrame: verticallyCenteredRect(forBounds: rect),
            in: controlView,
            editor: textObj,
            delegate: delegate,
            event: event
        )
    }

    override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        super.select(
            withFrame: verticallyCenteredRect(forBounds: rect),
            in: controlView,
            editor: textObj,
            delegate: delegate,
            start: selStart,
            length: selLength
        )
    }

    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let editor = super.setUpFieldEditorAttributes(textObj)
        if let tv = editor as? NSTextView {
            tv.drawsBackground = false
            tv.backgroundColor = .clear
            tv.insertionPointColor = customInsertionPointColor ?? .controlAccentColor
            tv.isAutomaticTextCompletionEnabled = false
            tv.isAutomaticSpellingCorrectionEnabled = false
            tv.isContinuousSpellCheckingEnabled = false
            tv.isGrammarCheckingEnabled = false
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.isAutomaticDashSubstitutionEnabled = false
            tv.isAutomaticTextReplacementEnabled = false
            tv.isAutomaticDataDetectionEnabled = false
            tv.isAutomaticLinkDetectionEnabled = false
            if #available(macOS 15.1, *) {
                tv.writingToolsBehavior = .none
            }
        }
        return editor
    }
}

/// Borderless, transparent `NSSearchField` subclass.
/// Using `NSSearchField` instead of plain `NSTextField` / SwiftUI `TextField` tells macOS AppKit &
/// `SafariPlatformSupport` that this field is a search/filter control rather than a login/form input,
/// completely preventing the 1-frame opaque `SPRoundedWindow` (AutoFill) white flash on cold launch.
private final class TransparentSearchField: NSSearchField {
    var allowBecomingFirstResponder: Bool = true
    var customIntrinsicHeight: CGFloat = 20

    override class var cellClass: AnyClass? {
        get { TransparentSearchFieldCell.self }
        set { super.cellClass = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let customCell = TransparentSearchFieldCell(textCell: "")
        self.cell = customCell
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        let customCell = TransparentSearchFieldCell(textCell: "")
        self.cell = customCell
        configure()
    }

    private func configure() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        isEditable = true
        isSelectable = true
        isEnabled = true
        isBezeled = false
        isBordered = false
        drawsBackground = false
        backgroundColor = .clear
        focusRingType = .none
        isAutomaticTextCompletionEnabled = false
        allowsCharacterPickerTouchBarItem = false
        sendsWholeSearchString = true
        sendsSearchStringImmediately = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    override var acceptsFirstResponder: Bool {
        allowBecomingFirstResponder && super.acceptsFirstResponder
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: customIntrinsicHeight)
    }

    override var isOpaque: Bool { false }
}

/// SwiftUI drop-in replacement for plain single-line `TextField` on macOS that completely avoids
/// `SafariPlatformSupport`'s `SPRoundedWindow` AutoFill cold-launch white flash while preserving
/// full IME (Pinyin/CJK) composition, Edit shortcuts (⌘A/⌘C/⌘V/⌘X/⌘Z), Escape forwarding, and Submit.
struct NoAutoFillTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    var isFocusable: Bool = true
    var font: NSFont = .systemFont(ofSize: 15)
    var textColor: NSColor = .white
    var placeholderColor: NSColor = NSColor.white.withAlphaComponent(0.45)
    var insertionPointColor: NSColor? = nil
    var alignment: NSTextAlignment = .natural
    var onSubmit: (() -> Void)? = nil
    var onPageDelta: ((Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = TransparentSearchField(frame: .zero)
        field.delegate = context.coordinator
        applyStyling(to: field)
        field.stringValue = text
        field.allowBecomingFirstResponder = isFocusable
        context.coordinator.desiredFocus = isFocused
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.desiredFocus = isFocused

        if let field = nsView as? TransparentSearchField {
            field.allowBecomingFirstResponder = isFocusable
            applyStyling(to: field)
        }

        // Preserve active IME (Chinese/Japanese/Korean) marked-text composition
        let hasMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !hasMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView, editor.string != text {
                editor.string = text
            }
        }

        // Synchronize programmatic focus changes without mutating SwiftUI state during view update
        let isCurrentlyFocused = (nsView.currentEditor() != nil)
            && (nsView.window?.firstResponder === nsView.currentEditor())
        if isFocused && isFocusable && !isCurrentlyFocused {
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView,
                      context.coordinator.desiredFocus,
                      let window = nsView.window,
                      window.isVisible else { return }
                let alreadyFocused = (nsView.currentEditor() != nil)
                    && (window.firstResponder === nsView.currentEditor())
                if !alreadyFocused {
                    window.makeFirstResponder(nsView)
                    if let editor = nsView.currentEditor() as? NSTextView {
                        let len = (editor.string as NSString).length
                        editor.setSelectedRange(NSRange(location: len, length: 0))
                    }
                }
            }
        } else if !isFocused && isCurrentlyFocused {
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView, !context.coordinator.desiredFocus else { return }
                if let window = nsView.window, window.firstResponder === nsView.currentEditor() {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    private func applyStyling(to field: TransparentSearchField) {
        if field.font != font {
            field.font = font
        }
        let targetHeight = ceil(font.ascender - font.descender + font.leading + 3.0)
        if field.customIntrinsicHeight != targetHeight {
            field.customIntrinsicHeight = targetHeight
            field.invalidateIntrinsicContentSize()
        }
        field.textColor = textColor
        field.alignment = alignment

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: placeholderColor,
            .paragraphStyle: paragraph
        ]
        let newPlaceholder = NSAttributedString(string: placeholder, attributes: attrs)
        if field.placeholderAttributedString != newPlaceholder {
            field.placeholderAttributedString = newPlaceholder
        }

        if let cell = field.cell as? TransparentSearchFieldCell {
            cell.customInsertionPointColor = insertionPointColor
        }
        if let editor = field.currentEditor() as? NSTextView {
            editor.drawsBackground = false
            editor.backgroundColor = .clear
            editor.insertionPointColor = insertionPointColor ?? .controlAccentColor
            editor.textColor = textColor
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate, NSTextFieldDelegate {
        var parent: NoAutoFillTextField
        var desiredFocus: Bool = false

        init(_ parent: NoAutoFillTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if !parent.isFocused {
                DispatchQueue.main.async {
                    self.parent.isFocused = true
                }
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if parent.isFocused {
                DispatchQueue.main.async {
                    self.parent.isFocused = false
                }
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let newValue = field.stringValue
            if parent.text != newValue {
                parent.text = newValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Never intercept Return/Escape/Arrows while the user is composing Pinyin/CJK marked text
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit?()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                control.window?.cancelOperation(nil)
                return true
            }
            if let onPageDelta = parent.onPageDelta, textView.string.isEmpty {
                if commandSelector == #selector(NSResponder.moveLeft(_:)) {
                    onPageDelta(-1)
                    return true
                }
                if commandSelector == #selector(NSResponder.moveRight(_:)) {
                    onPageDelta(1)
                    return true
                }
            }
            return false
        }
    }
}
