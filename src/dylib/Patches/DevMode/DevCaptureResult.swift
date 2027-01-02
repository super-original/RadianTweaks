import AppKit
import UniformTypeIdentifiers

/// An unobtrusive result attached to the originating pane. The clipboard,
/// thumbnail and save panel share the same PNG, including transparent pixels.
final class DevCaptureResult: NSGlassEffectView {
    private let preview=NSImageView()
    private let title=NSTextField(labelWithString:"")
    private let size=NSTextField(labelWithString:"")
    private let closeButton=NSButton()
    private let editButton=NSButton(title:"Edit",target:nil,action:nil)
    private let saveButton=NSButton(title:"Save As…",target:nil,action:nil)
    private let data:Data
    private let edit:()->Void
    private let dismiss:()->Void
    private var monitor:Any?
    private var saving=false

    init?(png:Data,scaled:Bool,edit:@escaping ()->Void,dismiss:@escaping ()->Void) {
        guard let rep=NSBitmapImageRep(data:png),let image=rep.cgImage else {return nil}
        data=png
        self.edit=edit
        self.dismiss=dismiss
        super.init(frame:.zero)
        style = .regular
        cornerRadius=21
        let content=NSView()
        contentView=content
        preview.image=NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.imageAlignment = .alignCenter
        preview.wantsLayer=true
        preview.layer?.backgroundColor=NSColor.systemGray.withAlphaComponent(0.13).cgColor
        preview.layer?.cornerRadius=11
        preview.layer?.cornerCurve = .continuous
        preview.layer?.masksToBounds=true
        let paste=NSPasteboard.general
        paste.clearContents()
        let copied=paste.setData(data,forType:.png)
        title.stringValue=copied ? (scaled ? "Scaled PNG copied" : "Copied") : "Copy failed"
        title.font = .systemFont(ofSize:13,weight:.semibold)
        size.stringValue="\(image.width) × \(image.height) px"
        size.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        size.textColor = .secondaryLabelColor
        closeButton.isBordered=false
        closeButton.image=NSImage(systemSymbolName:"xmark",accessibilityDescription:"Dismiss")
        closeButton.symbolConfiguration = .init(pointSize:11,weight:.semibold)
        closeButton.toolTip="Dismiss (Esc)"
        closeButton.action = #selector(close)
        saveButton.action = #selector(save)
        saveButton.toolTip = "Save As… (⌘S)"
        editButton.action = #selector(openEditor)
        editButton.toolTip = "Edit (E)"
        for button in [editButton,saveButton,closeButton] {
            button.target=self
            if button !== closeButton {
                button.bezelStyle = .glass
                button.borderShape = .capsule
                button.controlSize = .regular
                button.font = .systemFont(ofSize:12,weight:.medium)
            }
            content.addSubview(button)
        }
        for (button,icon) in [(editButton,"pencil"),(saveButton,"arrow.down.to.line")] {
            button.image=NSImage(systemSymbolName:icon,accessibilityDescription:nil)
            button.imagePosition = .imageLeading
            button.imageHugsTitle=true
            button.symbolConfiguration = .init(pointSize:12,weight:.medium)
        }
        for item in [title,size,preview] as [NSView] { content.addSubview(item) }
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.keyDown]) { [weak self] event in
            guard let self, self.window != nil, !self.saving else {return event}
            if event.type != .keyDown {
                if event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow,from:nil)) {self.close()}
            } else if event.window === self.window && !event.isARepeat {
                let flags=event.modifierFlags.intersection([.command,.option,.control,.shift])
                if flags == .command && event.keyCode==1 { self.save();return nil }
                if flags.isEmpty && event.keyCode==53 { self.close();return nil }
                if flags.isEmpty && event.keyCode==14 { self.openEditor();return nil }
                self.close()
            }
            return event
        }
    }
    required init?(coder:NSCoder) { nil }
    func position(in viewport:CGRect) {
        let w=min(310,viewport.width-24)
        let h=min(166,viewport.height-24)
        guard w>=200,h>=52 else {close();return}
        let show=h>=132
        let height=show ? h : 52
        frame=CGRect(x:viewport.maxX-w-12,y:viewport.maxY-height-12,width:w,height:height)
        let gutter:CGFloat=10
        let barY=show ? height-34 : 12
        closeButton.frame=CGRect(x:w-34,y:barY,width:28,height:28)
        title.frame=CGRect(x:14,y:barY+5,width:ceil(title.intrinsicContentSize.width)+2,height:18)
        size.frame=CGRect(x:title.frame.maxX+6,y:barY+6,width:max(0,w-title.frame.maxX-42),height:15)
        title.isHidden = !show
        size.isHidden = !show || size.frame.width < size.intrinsicContentSize.width
        preview.isHidden = !show
        preview.frame=CGRect(x:gutter,y:46,width:w-2*gutter,height:max(0,height-85))
        let buttonWidth=floor((w-(show ? 0 : 28)-2*gutter-8)/2)
        let y:CGFloat=show ? gutter : 12
        editButton.frame=CGRect(x:gutter,y:y,width:buttonWidth,height:28)
        saveButton.frame=editButton.frame.offsetBy(dx:buttonWidth+8,dy:0)
        for b in [editButton,saveButton] { b.imagePosition = buttonWidth < 100 ? .noImage : .imageLeading }
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil,let monitor { NSEvent.removeMonitor(monitor);self.monitor=nil }
        super.viewWillMove(toWindow:newWindow)
    }
    @objc private func close() { dismiss() }
    @objc private func openEditor() { dismiss();edit() }
    @objc private func save() {
        guard let window,!saving else {return}
        saving=true
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.png]
        panel.nameFieldStringValue="Capture.png"
        panel.beginSheetModal(for:window) { [self] result in
            saving=false
            guard result == .OK,let url=panel.url else {return}
            do { try data.write(to:url,options:.atomic);close() }
            catch { NSApp.presentError(error) }
        }
    }
}
