import AppKit
import Foundation

@MainActor
enum Dialogs {
    /// Presents a native modal dialog allowing the user to pick a text encoding
    /// for `file` while inspecting a live read-only preview for each candidate.
    ///
    /// Confirming proceeds to convert the file to UTF-8 with BOM (updating the
    /// original file in place when both the file and its containing folder are
    /// writable, or opening a converted copy otherwise). Cancelling returns
    /// `nil` without writing to disk.
    ///
    /// - Parameters:
    ///   - file: The CSV file URL being opened.
    ///   - previews: Ordered candidate encodings and their decoded preview text.
    /// - Returns: The selected index into `previews`, or `nil` if cancelled or unavailable.
    static func chooseEncoding(
        file: URL,
        previews: [(name: String, text: String)]
    ) -> Int? {
        activateApplication()
        let controller = EncodingDialogController(file: file, previews: previews)
        return controller.runModal()
    }

    /// Presents a single concise native modal notice after Excel accepts an open
    /// request for a batch of converted copies whose original files or
    /// containing folders were not writable in place, reminding the user to
    /// Save As if they make edits. Does nothing when `files` is empty.
    ///
    /// - Parameter files: Original CSV file URLs that were opened via converted copies.
    static func showReadOnlyCopies(files: [URL]) {
        guard !files.isEmpty else { return }
        activateApplication()

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.readOnlyCopiesTitle(count: files.count)
        alert.informativeText = L10n.readOnlyCopiesMessage(count: files.count)
        alert.accessoryView = makeReadOnlyCopiesAccessoryView(files: files)

        let okButton = alert.addButton(withTitle: L10n.okButtonTitle)
        okButton.keyEquivalent = "\r"
        okButton.setAccessibilityLabel(L10n.okButtonTitle)

        alert.layout()
        alert.window.title = L10n.readOnlyCopiesWindowTitle
        alert.window.setAccessibilityIdentifier("OpenCSVInExcel.ReadOnlyCopiesAlert")
        alert.window.setAccessibilityLabel(alert.messageText)

        _ = alert.runModal()
    }

    /// Presents a native modal error alert describing a failure.
    ///
    /// - Parameters:
    ///   - file: Optional related file URL whose name and path are shown to the user.
    ///   - message: Human-readable error details.
    static func showError(file: URL?, message: String) {
        activateApplication()

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = L10n.errorTitle(for: file)
        alert.informativeText = L10n.errorInformativeText(file: file, message: message)

        let okButton = alert.addButton(withTitle: L10n.okButtonTitle)
        okButton.keyEquivalent = "\r"
        okButton.setAccessibilityLabel(L10n.okButtonTitle)

        alert.layout()
        alert.window.title = L10n.errorWindowTitle
        alert.window.setAccessibilityLabel(alert.messageText)

        _ = alert.runModal()
    }

    /// Presents a native modal help dialog for direct app launches, explaining
    /// Finder "Open With" usage, in-place UTF-8 BOM updates, pass-through for
    /// files that already have a UTF-8 BOM, copy fallback when a file or its
    /// folder is not writable, and no-write cancellation.
    static func showHelp() {
        activateApplication()

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.helpTitle
        alert.informativeText = L10n.helpSubtitle
        alert.accessoryView = makeHelpAccessoryView()

        let okButton = alert.addButton(withTitle: L10n.okButtonTitle)
        okButton.keyEquivalent = "\r"
        okButton.setAccessibilityLabel(L10n.okButtonTitle)

        alert.layout()
        alert.window.title = L10n.helpWindowTitle
        alert.window.setAccessibilityLabel(L10n.helpTitle)

        _ = alert.runModal()
    }

    // MARK: - Application Activation

    private static func activateApplication() {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            app.setActivationPolicy(.accessory)
        }
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Read-Only Copies Accessory Content

    private static func makeReadOnlyCopiesAccessoryView(files: [URL]) -> NSView {
        let width: CGFloat = 410
        let minHeight: CGFloat = 44
        let maxHeight: CGFloat = 156
        let inset = NSSize(width: 10, height: 8)

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: maxHeight))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.focusRingType = .default

        let contentWidth = max(1, scrollView.contentSize.width)
        let textView = ReadOnlyPreviewTextView(
            frame: NSRect(x: 0, y: 0, width: contentWidth, height: maxHeight)
        )
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = inset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: max(1, contentWidth - inset.width * 2),
            height: CGFloat.greatestFiniteMagnitude
        )

        let formattedList = makeReadOnlyCopiesAttributedList(files: files)
        textView.textStorage?.setAttributedString(formattedList)

        let measuredHeight: CGFloat
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            measuredHeight = ceil(usedRect.height) + inset.height * 2 + 4
        } else {
            measuredHeight = maxHeight
        }

        let finalHeight = min(max(measuredHeight, minHeight), maxHeight)
        scrollView.frame = NSRect(x: 0, y: 0, width: width, height: finalHeight)
        scrollView.documentView = textView

        let finalContentSize = scrollView.contentSize
        textView.minSize = NSSize(width: 0, height: finalContentSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.setFrameSize(
            NSSize(
                width: finalContentSize.width,
                height: max(measuredHeight, finalContentSize.height)
            )
        )
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let finalUsed = ceil(layoutManager.usedRect(for: textContainer).height) + inset.height * 2 + 4
            textView.setFrameSize(
                NSSize(
                    width: finalContentSize.width,
                    height: max(finalUsed, finalContentSize.height)
                )
            )
        }

        textView.scroll(NSPoint.zero)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)

        scrollView.setAccessibilityLabel(L10n.readOnlyCopiesListAccessibilityLabel)
        textView.setAccessibilityLabel(L10n.readOnlyCopiesListAccessibilityLabel)
        textView.setAccessibilityHelp(L10n.readOnlyCopiesListAccessibilityHelp)
        textView.setAccessibilityIdentifier("OpenCSVInExcel.ReadOnlyCopiesFileList")

        return scrollView
    }

    private static func makeReadOnlyCopiesAttributedList(files: [URL]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let nameFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        let pathFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)

        let singleNameParagraph = NSMutableParagraphStyle()
        singleNameParagraph.lineBreakMode = .byCharWrapping
        singleNameParagraph.paragraphSpacing = 2

        let singlePathParagraph = NSMutableParagraphStyle()
        singlePathParagraph.lineBreakMode = .byCharWrapping

        let listItemParagraph = NSMutableParagraphStyle()
        listItemParagraph.lineBreakMode = .byWordWrapping
        listItemParagraph.headIndent = 12
        listItemParagraph.paragraphSpacing = 4

        for (index, file) in files.enumerated() {
            let name = L10n.displayFileName(for: file)
            let parentPath = (file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath

            if index > 0 {
                result.append(NSAttributedString(string: "\n"))
            }

            if files.count == 1 {
                result.append(NSAttributedString(
                    string: name,
                    attributes: [
                        .font: nameFont,
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: singleNameParagraph,
                    ]
                ))
                if !parentPath.isEmpty {
                    result.append(NSAttributedString(
                        string: "\n\(parentPath)",
                        attributes: [
                            .font: pathFont,
                            .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: singlePathParagraph,
                        ]
                    ))
                }
            } else {
                result.append(NSAttributedString(
                    string: "• \(name)",
                    attributes: [
                        .font: nameFont,
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: listItemParagraph,
                    ]
                ))
                if !parentPath.isEmpty {
                    result.append(NSAttributedString(
                        string: " — \(parentPath)",
                        attributes: [
                            .font: pathFont,
                            .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: listItemParagraph,
                        ]
                    ))
                }
            }
        }

        return result
    }

    // MARK: - Help Dialog Content

    private static func makeHelpAccessoryView() -> NSView {
        let width: CGFloat = 440
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 10))

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14

        let openSection = makeHelpSection(
            symbolName: "doc.text",
            title: L10n.helpFinderSectionTitle,
            body: L10n.helpFinderSectionBody,
            totalWidth: width
        )
        let separator = NSBox()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator

        let behaviorSection = makeHelpSection(
            symbolName: "square.and.pencil",
            title: L10n.helpFileBehaviorSectionTitle,
            body: L10n.helpFileBehaviorSectionBody,
            totalWidth: width
        )

        stack.addArrangedSubview(openSection)
        stack.addArrangedSubview(separator)
        stack.addArrangedSubview(behaviorSection)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            stack.widthAnchor.constraint(equalToConstant: width),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        container.layoutSubtreeIfNeeded()
        let fitted = stack.fittingSize
        container.frame = NSRect(x: 0, y: 0, width: width, height: ceil(fitted.height) + 8)
        return container
    }

    private static func makeHelpSection(
        symbolName: String,
        title: String,
        body: String,
        totalWidth: CGFloat
    ) -> NSView {
        let iconSize: CGFloat = 20
        let spacing: CGFloat = 10
        let textWidth = totalWidth - iconSize - spacing

        let row = NSStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = spacing

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        iconView.contentTintColor = .controlAccentColor
        iconView.setAccessibilityElement(false)

        let titleField = NSTextField(wrappingLabelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.preferredMaxLayoutWidth = textWidth

        let bodyField = NSTextField(wrappingLabelWithString: body)
        bodyField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        bodyField.textColor = .secondaryLabelColor
        bodyField.preferredMaxLayoutWidth = textWidth

        let textStack = NSStackView(views: [titleField, bodyField])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(textStack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: iconSize),
            iconView.heightAnchor.constraint(equalToConstant: iconSize),
            textStack.widthAnchor.constraint(equalToConstant: textWidth),
        ])

        return row
    }
}

// MARK: - Encoding Selection Dialog Controller

@MainActor
private final class EncodingDialogController: NSObject, NSWindowDelegate {
    private let file: URL
    private let previews: [(name: String, text: String)]

    private let panel: EncodingModalPanel
    private let encodingLabel: NSTextField
    private let encodingPopUp: NSPopUpButton
    private let previewLabel: NSTextField
    private let previewStatusLabel: NSTextField
    private let previewScrollView: NSScrollView
    private let previewTextView: ReadOnlyPreviewTextView
    private let cancelButton: NSButton
    private let confirmButton: NSButton

    private var selectedIndex: Int?

    init(file: URL, previews: [(name: String, text: String)]) {
        self.file = file
        self.previews = previews

        let initialRect = NSRect(x: 0, y: 0, width: 580, height: 450)
        self.panel = EncodingModalPanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        self.encodingLabel = NSTextField(labelWithString: L10n.encodingFieldLabel)
        self.encodingPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.previewLabel = NSTextField(labelWithString: L10n.previewHeaderLabel)
        self.previewStatusLabel = NSTextField(labelWithString: "")
        self.previewScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 540, height: 210))
        self.previewTextView = ReadOnlyPreviewTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 210))
        self.cancelButton = NSButton(title: L10n.cancelButtonTitle, target: nil, action: nil)
        self.confirmButton = NSButton(title: L10n.confirmButtonTitle, target: nil, action: nil)

        super.init()

        configurePanel()
        buildLayout()
        populateEncodings()
        configureKeyboardAndAccessibility()
        updatePreview(announceChange: false)
    }

    func runModal() -> Int? {
        panel.layoutIfNeeded()
        syncPreviewMinimumSize()
        panel.center()
        if previews.isEmpty {
            panel.makeFirstResponder(cancelButton)
        } else {
            panel.makeFirstResponder(encodingPopUp)
        }

        let response = NSApplication.shared.runModal(for: panel)
        panel.orderOut(nil)

        guard response == .OK,
              let index = selectedIndex,
              previews.indices.contains(index)
        else {
            return nil
        }
        return index
    }

    // MARK: - Setup

    private func configurePanel() {
        panel.title = L10n.chooseEncodingWindowTitle
        panel.minSize = NSSize(width: 480, height: 365)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .normal
        panel.delegate = self

        panel.onCancel = { [weak self] in
            self?.cancelSelection()
        }
        panel.onConfirm = { [weak self] in
            self?.confirmSelection()
        }
    }

    private func buildLayout() {
        guard let contentView = panel.contentView else { return }

        let rootStack = NSStackView()
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14

        // Header: file icon + prompt title + file name
        let headerRow = NSStackView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12

        let fileIconView = NSImageView()
        fileIconView.translatesAutoresizingMaskIntoConstraints = false
        fileIconView.imageScaling = .scaleProportionallyUpOrDown
        fileIconView.image = resolvedFileIcon()
        fileIconView.setAccessibilityElement(false)

        let titleField = NSTextField(labelWithString: L10n.chooseEncodingPromptTitle)
        titleField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let displayName = L10n.displayFileName(for: file)
        let fileNameField = NSTextField(labelWithString: displayName)
        fileNameField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        fileNameField.textColor = .secondaryLabelColor
        fileNameField.lineBreakMode = .byTruncatingMiddle
        fileNameField.toolTip = file.path
        fileNameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileNameField.setAccessibilityLabel(L10n.fileNameAccessibilityLabel(fileName: displayName))

        let titleStack = NSStackView(views: [titleField, fileNameField])
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        headerRow.addArrangedSubview(fileIconView)
        headerRow.addArrangedSubview(titleStack)
        headerRow.setContentHuggingPriority(.required, for: .vertical)

        // Encoding selector row
        let encodingRow = NSStackView()
        encodingRow.translatesAutoresizingMaskIntoConstraints = false
        encodingRow.orientation = .horizontal
        encodingRow.alignment = .firstBaseline
        encodingRow.spacing = 8

        encodingLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        encodingLabel.textColor = .labelColor
        encodingLabel.setContentHuggingPriority(.required, for: .horizontal)
        encodingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        encodingPopUp.translatesAutoresizingMaskIntoConstraints = false
        encodingPopUp.target = self
        encodingPopUp.action = #selector(encodingSelectionChanged(_:))
        encodingPopUp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        encodingPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        encodingRow.addArrangedSubview(encodingLabel)
        encodingRow.addArrangedSubview(encodingPopUp)
        encodingRow.setContentHuggingPriority(.required, for: .vertical)

        // Preview header row
        let previewHeaderRow = NSStackView()
        previewHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        previewHeaderRow.orientation = .horizontal
        previewHeaderRow.alignment = .firstBaseline
        previewHeaderRow.spacing = 8

        previewLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        previewLabel.textColor = .labelColor
        previewLabel.setContentHuggingPriority(.required, for: .horizontal)

        previewStatusLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        previewStatusLabel.textColor = .secondaryLabelColor
        previewStatusLabel.alignment = .right
        previewStatusLabel.lineBreakMode = .byTruncatingTail
        previewStatusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        previewStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let previewHeaderSpacer = NSView()
        previewHeaderSpacer.translatesAutoresizingMaskIntoConstraints = false
        previewHeaderSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        previewHeaderSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        previewHeaderRow.addArrangedSubview(previewLabel)
        previewHeaderRow.addArrangedSubview(previewHeaderSpacer)
        previewHeaderRow.addArrangedSubview(previewStatusLabel)
        previewHeaderRow.setContentHuggingPriority(.required, for: .vertical)

        // Read-only scrollable preview
        configurePreviewScrollView()
        previewScrollView.setContentHuggingPriority(.init(1), for: .vertical)

        let previewSection = NSStackView(views: [previewHeaderRow, previewScrollView])
        previewSection.translatesAutoresizingMaskIntoConstraints = false
        previewSection.orientation = .vertical
        previewSection.alignment = .leading
        previewSection.spacing = 6
        previewSection.setContentHuggingPriority(.init(1), for: .vertical)

        // Guidance caption
        let hintLabel = NSTextField(wrappingLabelWithString: L10n.chooseEncodingHint)
        hintLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.setContentHuggingPriority(.required, for: .vertical)
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Action buttons
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelButtonClicked(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)

        confirmButton.bezelStyle = .rounded
        confirmButton.target = self
        confirmButton.action = #selector(confirmButtonClicked(_:))
        confirmButton.keyEquivalent = "\r"
        confirmButton.setContentHuggingPriority(.required, for: .horizontal)

        let buttonSpacer = NSView()
        buttonSpacer.translatesAutoresizingMaskIntoConstraints = false
        buttonSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        buttonSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let buttonRow = NSStackView(views: [buttonSpacer, cancelButton, confirmButton])
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10
        buttonRow.setContentHuggingPriority(.required, for: .vertical)

        rootStack.addArrangedSubview(headerRow)
        rootStack.addArrangedSubview(encodingRow)
        rootStack.addArrangedSubview(previewSection)
        rootStack.addArrangedSubview(hintLabel)
        rootStack.addArrangedSubview(buttonRow)

        contentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),

            fileIconView.widthAnchor.constraint(equalToConstant: 36),
            fileIconView.heightAnchor.constraint(equalToConstant: 36),

            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            encodingRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            previewSection.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            previewHeaderRow.widthAnchor.constraint(equalTo: previewSection.widthAnchor),
            previewScrollView.widthAnchor.constraint(equalTo: previewSection.widthAnchor),
            previewScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            hintLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),

            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),
            confirmButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),
        ])
    }

    private func configurePreviewScrollView() {
        previewScrollView.translatesAutoresizingMaskIntoConstraints = false
        previewScrollView.hasVerticalScroller = true
        previewScrollView.hasHorizontalScroller = true
        previewScrollView.autohidesScrollers = true
        previewScrollView.borderType = .bezelBorder
        previewScrollView.drawsBackground = true
        previewScrollView.backgroundColor = .textBackgroundColor
        previewScrollView.focusRingType = .default

        previewTextView.isEditable = false
        previewTextView.isSelectable = true
        previewTextView.isRichText = false
        previewTextView.importsGraphics = false
        previewTextView.allowsUndo = false
        previewTextView.usesFindBar = false
        previewTextView.isAutomaticQuoteSubstitutionEnabled = false
        previewTextView.isAutomaticDashSubstitutionEnabled = false
        previewTextView.isAutomaticTextReplacementEnabled = false
        previewTextView.isAutomaticSpellingCorrectionEnabled = false
        previewTextView.isAutomaticLinkDetectionEnabled = false
        previewTextView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        previewTextView.textColor = .textColor
        previewTextView.backgroundColor = .textBackgroundColor
        previewTextView.drawsBackground = true
        previewTextView.textContainerInset = NSSize(width: 10, height: 8)

        // Preserve CSV rows on single lines with horizontal scrolling for clarity.
        previewTextView.isVerticallyResizable = true
        previewTextView.isHorizontallyResizable = true
        previewTextView.autoresizingMask = []
        previewTextView.minSize = previewScrollView.contentSize
        previewTextView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        previewTextView.textContainer?.widthTracksTextView = false
        previewTextView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )

        previewScrollView.documentView = previewTextView
    }

    private func populateEncodings() {
        encodingPopUp.removeAllItems()

        if previews.isEmpty {
            let emptyItem = NSMenuItem(
                title: L10n.noEncodingsOption,
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.tag = -1
            encodingPopUp.menu?.addItem(emptyItem)
            encodingPopUp.isEnabled = false
            confirmButton.isEnabled = false
            selectedIndex = nil
            return
        }

        // Insert NSMenuItems directly so duplicate encoding titles never collapse
        // or shift indices.
        for (index, preview) in previews.enumerated() {
            let item = NSMenuItem(title: preview.name, action: nil, keyEquivalent: "")
            item.tag = index
            encodingPopUp.menu?.addItem(item)
        }

        encodingPopUp.selectItem(withTag: 0)
        encodingPopUp.isEnabled = true
        confirmButton.isEnabled = true
        selectedIndex = 0
    }

    private func configureKeyboardAndAccessibility() {
        panel.defaultButtonCell = confirmButton.cell as? NSButtonCell
        panel.initialFirstResponder = previews.isEmpty ? cancelButton : encodingPopUp

        // Complete circular keyboard focus loop without traps.
        encodingPopUp.nextKeyView = previewTextView
        previewTextView.nextKeyView = cancelButton
        cancelButton.nextKeyView = confirmButton
        confirmButton.nextKeyView = encodingPopUp

        panel.setAccessibilityTitle(L10n.chooseEncodingWindowTitle)
        panel.setAccessibilityIdentifier("OpenCSVInExcel.ChooseEncodingDialog")

        encodingPopUp.setAccessibilityTitleUIElement(encodingLabel)
        encodingPopUp.setAccessibilityLabel(L10n.encodingAccessibilityLabel)
        encodingPopUp.setAccessibilityHelp(L10n.encodingAccessibilityHelp)
        encodingPopUp.setAccessibilityIdentifier("OpenCSVInExcel.EncodingPopUp")

        previewScrollView.setAccessibilityTitleUIElement(previewLabel)
        previewScrollView.setAccessibilityLabel(L10n.previewAccessibilityLabel)
        previewTextView.setAccessibilityTitleUIElement(previewLabel)
        previewTextView.setAccessibilityLabel(L10n.previewAccessibilityLabel)
        previewTextView.setAccessibilityHelp(L10n.previewAccessibilityHelp)
        previewTextView.setAccessibilityIdentifier("OpenCSVInExcel.PreviewTextView")

        cancelButton.setAccessibilityLabel(L10n.cancelButtonTitle)
        cancelButton.setAccessibilityHelp(L10n.cancelButtonAccessibilityHelp)
        cancelButton.setAccessibilityIdentifier("OpenCSVInExcel.CancelButton")
        confirmButton.setAccessibilityLabel(L10n.confirmButtonTitle)
        confirmButton.setAccessibilityHelp(L10n.confirmButtonAccessibilityHelp)
        confirmButton.setAccessibilityIdentifier("OpenCSVInExcel.ConfirmButton")
    }

    private func resolvedFileIcon() -> NSImage? {
        if FileManager.default.fileExists(atPath: file.path) {
            return NSWorkspace.shared.icon(forFile: file.path)
        }
        let config = NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)
        return NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    // MARK: - Preview Updates

    private func updatePreview(announceChange: Bool) {
        let baseFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        guard let index = selectedIndex, previews.indices.contains(index) else {
            previewStatusLabel.stringValue = L10n.readOnlyBadge
            setPreviewText(
                L10n.noEncodingsPreviewPlaceholder,
                color: .secondaryLabelColor,
                font: NSFont.systemFont(ofSize: NSFont.systemFontSize)
            )
            return
        }

        let candidate = previews[index]
        previewStatusLabel.stringValue = L10n.previewStatus(encodingName: candidate.name)

        if candidate.text.isEmpty {
            setPreviewText(
                L10n.emptyPreviewPlaceholder,
                color: .secondaryLabelColor,
                font: NSFont.systemFont(ofSize: NSFont.systemFontSize)
            )
        } else {
            setPreviewText(candidate.text, color: .textColor, font: baseFont)
        }

        // Scroll back to top-left so the user immediately sees the beginning of the file.
        previewTextView.scroll(NSPoint.zero)
        previewScrollView.contentView.scroll(to: .zero)
        previewScrollView.reflectScrolledClipView(previewScrollView.contentView)

        if announceChange {
            let announcement = L10n.previewUpdatedAnnouncement(encodingName: candidate.name)
            NSAccessibility.post(
                element: panel,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: announcement,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ]
            )
        }
    }

    private func setPreviewText(_ text: String, color: NSColor, font: NSFont) {
        let visibleSize = previewScrollView.contentSize
        previewTextView.minSize = visibleSize

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        previewTextView.textStorage?.setAttributedString(attributed)
        if let layoutManager = previewTextView.layoutManager,
           let textContainer = previewTextView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
        }
        previewTextView.sizeToFit()
        syncPreviewMinimumSize()
    }

    private func syncPreviewMinimumSize() {
        let visibleSize = previewScrollView.contentSize
        previewTextView.minSize = visibleSize
        if previewTextView.frame.width < visibleSize.width || previewTextView.frame.height < visibleSize.height {
            previewTextView.setFrameSize(
                NSSize(
                    width: max(previewTextView.frame.width, visibleSize.width),
                    height: max(previewTextView.frame.height, visibleSize.height)
                )
            )
        }
    }

    // MARK: - Actions & Window Delegate

    @objc private func encodingSelectionChanged(_ sender: NSPopUpButton) {
        let tag = sender.selectedTag()
        guard previews.indices.contains(tag), tag != selectedIndex else { return }
        selectedIndex = tag
        updatePreview(announceChange: true)
    }

    @objc private func cancelButtonClicked(_ sender: NSButton) {
        cancelSelection()
    }

    @objc private func confirmButtonClicked(_ sender: NSButton) {
        confirmSelection()
    }

    private func cancelSelection() {
        selectedIndex = nil
        if NSApplication.shared.modalWindow === panel {
            NSApplication.shared.stopModal(withCode: .cancel)
        }
    }

    private func confirmSelection() {
        guard confirmButton.isEnabled,
              let index = selectedIndex,
              previews.indices.contains(index)
        else {
            NSSound.beep()
            return
        }
        if NSApplication.shared.modalWindow === panel {
            NSApplication.shared.stopModal(withCode: .OK)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelSelection()
        return false
    }

    func windowDidResize(_ notification: Notification) {
        syncPreviewMinimumSize()
    }
}

// MARK: - Modal Panel & Keyboard-Friendly Read-Only Text View

@MainActor
private final class EncodingModalPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.isEmpty {
            // Escape
            if event.keyCode == 53 {
                onCancel?()
                return true
            }
            // Return or Numpad Enter
            if event.keyCode == 36 || event.keyCode == 76 {
                onConfirm?()
                return true
            }
        }

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w", ".":
                onCancel?()
                return true
            case "c":
                if NSApplication.shared.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) {
                    return true
                }
            case "a":
                if NSApplication.shared.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self) {
                    return true
                }
            default:
                break
            }
        }

        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ReadOnlyPreviewTextView: NSTextView {
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Allow Tab / Shift+Tab to move focus out of the read-only preview.
        if event.keyCode == 48 {
            if flags.isEmpty {
                window?.selectNextKeyView(self)
                return
            }
            if flags == .shift {
                window?.selectPreviousKeyView(self)
                return
            }
        }
        super.keyDown(with: event)
    }
}

// MARK: - System Language Localization (Chinese / English)

private enum L10n {
    private static var isChinese: Bool {
        if let first = Locale.preferredLanguages.first?.lowercased(), !first.isEmpty {
            return first.hasPrefix("zh")
        }
        if let code = Locale.current.language.languageCode?.identifier.lowercased() {
            return code.hasPrefix("zh")
        }
        return false
    }

    static func displayFileName(for file: URL) -> String {
        let name = file.lastPathComponent
        return name.isEmpty ? file.path : name
    }

    // Shared
    static var okButtonTitle: String { isChinese ? "好" : "OK" }
    static var cancelButtonTitle: String { isChinese ? "取消" : "Cancel" }
    static var confirmButtonTitle: String { isChinese ? "确认" : "Confirm" }

    // Choose Encoding
    static var chooseEncodingWindowTitle: String {
        isChinese ? "选择文件编码" : "Choose File Encoding"
    }

    static var chooseEncodingPromptTitle: String {
        isChinese ? "选择此 CSV 文件的文本编码" : "Choose the text encoding for this CSV file"
    }

    static var encodingFieldLabel: String {
        isChinese ? "候选编码：" : "Encoding:"
    }

    static var previewHeaderLabel: String {
        isChinese ? "内容预览" : "Preview"
    }

    static var readOnlyBadge: String {
        isChinese ? "只读预览" : "Read-only preview"
    }

    static func previewStatus(encodingName: String) -> String {
        isChinese ? "\(encodingName) · 只读预览" : "\(encodingName) · Read-only preview"
    }

    static var chooseEncodingHint: String {
        isChinese
            ? "请选择预览中文字与符号显示正常的编码。确认后会将原文件更新为 UTF-8（含 BOM）并在 Excel 中打开；若原文件或所在目录不可写则打开转换副本。点击「取消」不会写入或修改文件。"
            : "Select the encoding that displays characters clearly above. Confirming updates the original file in place to UTF-8 with BOM and opens it in Excel, or opens a converted copy if the file or its folder is not writable. Cancelling writes nothing."
    }

    static var cancelButtonAccessibilityHelp: String {
        isChinese
            ? "取消打开，不会写入或修改原文件。"
            : "Cancel without writing or modifying the file."
    }

    static var confirmButtonAccessibilityHelp: String {
        isChinese
            ? "按所选编码将原文件更新为 UTF-8（含 BOM）并在 Excel 中打开；若原文件或所在目录不可写则打开转换副本。"
            : "Convert the original file in place to UTF-8 with BOM using the selected encoding and open it in Excel, or open a converted copy if the file or its folder is not writable."
    }

    static var noEncodingsOption: String {
        isChinese ? "无可用编码" : "No encodings available"
    }

    static var noEncodingsPreviewPlaceholder: String {
        isChinese ? "没有可预览的候选编码。" : "No candidate encodings are available to preview."
    }

    static var emptyPreviewPlaceholder: String {
        isChinese ? "（预览内容为空）" : "(Preview is empty)"
    }

    static func fileNameAccessibilityLabel(fileName: String) -> String {
        isChinese ? "文件名：\(fileName)" : "File name: \(fileName)"
    }

    static var encodingAccessibilityLabel: String {
        isChinese ? "候选文本编码" : "Candidate text encoding"
    }

    static var encodingAccessibilityHelp: String {
        isChinese
            ? "切换候选编码以更新下方只读预览内容。"
            : "Switch between candidate encodings to update the read-only preview below."
    }

    static var previewAccessibilityLabel: String {
        isChinese ? "CSV 文件只读内容预览" : "Read-only CSV content preview"
    }

    static var previewAccessibilityHelp: String {
        isChinese
            ? "只读预览区域，可滚动或复制文本以核对编码是否正确，按 Tab 键可切换焦点。"
            : "Read-only preview area. Scroll or copy text to verify encoding, and press Tab to move focus."
    }

    static func previewUpdatedAnnouncement(encodingName: String) -> String {
        isChinese
            ? "预览已更新为 \(encodingName)"
            : "Preview updated to \(encodingName)"
    }

    // Converted Copies Notice (shown after Excel accepts the open request)
    static var readOnlyCopiesWindowTitle: String {
        isChinese ? "Open CSV in Excel — 副本打开提示" : "Open CSV in Excel — Opened as Copies"
    }

    static func readOnlyCopiesTitle(count: Int) -> String {
        if count == 1 {
            return isChinese ? "已通过转换副本打开" : "Opened as a Converted Copy"
        }
        return isChinese
            ? "以下 \(count) 个文件已通过转换副本打开"
            : "\(count) Files Opened as Converted Copies"
    }

    static func readOnlyCopiesMessage(count: Int) -> String {
        if count == 1 {
            return isChinese
                ? "由于原文件或所在目录不可写，无法原地更新为 UTF-8（含 BOM），已在 Excel 中打开转换后的副本。如需保留修改，请在 Excel 中另存为新文件。"
                : "Because the original file or its folder is not writable, it could not be updated to UTF-8 with BOM in place, so a converted copy was opened in Excel. Use Save As in Excel to keep any edits."
        }
        return isChinese
            ? "由于以下原文件或其所在目录不可写，无法原地更新为 UTF-8（含 BOM），已在 Excel 中打开转换后的副本。如需保留修改，请在 Excel 中另存为新文件。"
            : "Because these original files or their folders are not writable, they could not be updated to UTF-8 with BOM in place, so converted copies were opened in Excel. Use Save As in Excel to keep any edits."
    }

    static var readOnlyCopiesListAccessibilityLabel: String {
        isChinese ? "已通过转换副本打开的原文件列表" : "Original files opened via converted copies"
    }

    static var readOnlyCopiesListAccessibilityHelp: String {
        isChinese
            ? "原文件列表，可滚动或复制路径，按 Tab 键可切换到确认按钮。"
            : "List of original files opened as copies. Scroll or copy paths, and press Tab to move to the OK button."
    }

    // Error Alert
    static var errorWindowTitle: String {
        isChinese ? "Open CSV in Excel — 错误" : "Open CSV in Excel — Error"
    }

    static func errorTitle(for file: URL?) -> String {
        guard let file else {
            return isChinese ? "发生错误" : "An Error Occurred"
        }
        let name = displayFileName(for: file)
        return isChinese ? "无法处理“\(name)”" : "Unable to Process “\(name)”"
    }

    static func errorInformativeText(file: URL?, message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseMessage = trimmed.isEmpty
            ? (isChinese ? "发生了未知错误，请稍后重试。" : "An unknown error occurred. Please try again.")
            : trimmed

        guard let file else { return baseMessage }
        let path = file.path
        if path.isEmpty || baseMessage.contains(path) {
            return baseMessage
        }
        return isChinese
            ? "\(baseMessage)\n\n文件位置：\(path)"
            : "\(baseMessage)\n\nFile location: \(path)"
    }

    // Direct Launch Help
    static var helpWindowTitle: String {
        isChinese ? "Open CSV in Excel 使用说明" : "How to Use Open CSV in Excel"
    }

    static var helpTitle: String {
        isChinese ? "Open CSV in Excel 使用说明" : "How to Use Open CSV in Excel"
    }

    static var helpSubtitle: String {
        isChinese
            ? "请从 Finder 通过「打开方式」使用 Open CSV in Excel 打开 CSV 文件。"
            : "Use Finder’s Open With menu to open CSV files with Open CSV in Excel."
    }

    static var helpFinderSectionTitle: String {
        isChinese ? "通过 Finder 打开方式使用" : "Open from Finder"
    }

    static var helpFinderSectionBody: String {
        isChinese
            ? "1. 在 Finder 中右键点击 .csv 文件，选择「打开方式」→「Open CSV in Excel」，或将文件拖放到 Open CSV in Excel 图标上。\n2. 如需设为默认方式：选中任意 .csv 文件，按 ⌘I 打开「显示简介」，在「打开方式」中选择「Open CSV in Excel」，再点击「全部更改…」。"
            : "1. Control-click a .csv file in Finder and choose Open With → Open CSV in Excel, or drag the file onto the Open CSV in Excel icon.\n2. To set as default: select a .csv file, press ⌘I (Get Info), choose Open CSV in Excel under Open with, and click Change All…."
    }

    static var helpFileBehaviorSectionTitle: String {
        isChinese ? "文件转换与修改说明" : "How Files Are Handled"
    }

    static var helpFileBehaviorSectionBody: String {
        isChinese
            ? "• 需转换编码时，打开前会将原文件就地更新为 UTF-8（含 BOM），便于 Excel 正确显示并直接保存。\n• 已有 UTF-8 BOM 的文件会原样打开，不做修改。\n• 若原文件或所在目录不可写且需转换，将在 Excel 中打开转换后的副本；如需保留修改请另存。\n• 在编码选择中点击「取消」不会写入或修改文件。"
            : "• Files needing conversion are updated in place to UTF-8 with BOM before opening so Excel displays them cleanly and saves directly.\n• Files that already have a UTF-8 BOM open as-is without modification.\n• If a file or its folder is not writable and conversion is needed, a converted copy opens in Excel; use Save As to keep edits.\n• Cancelling encoding selection writes nothing."
    }
}
