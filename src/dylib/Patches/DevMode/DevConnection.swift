import SwiftUI
import SecurityInterface

/// Use only information from this pane. Do not make a separate network
/// request, reveal query strings, or offer certificate trust overrides.
struct DevConnection: View {
    let site: DevSite
    weak var container:NSView?
    let inspect:([SecCertificate])->Void
    @DevState private var request:RTDevPage?
    @DevState private var certificates:[SecCertificate]=[]
    @DevState private var loading=true
    @DevState private var context=""
    private var https:Bool { site.address.lowercased().hasPrefix("https:") }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Label(site.host,systemImage:https ? "lock" : "lock.open")
                .font(.system(size:13,weight:.semibold)).lineLimit(2)
            Text(https ? "HTTPS connection" : "HTTP connection · Unencrypted")
                .font(.system(size:12,weight:.medium))
            if !context.isEmpty {Text(context).font(.system(size:12)).foregroundStyle(.secondary)}
            if https {
                Divider()
                if loading { Text("Reading certificate…").foregroundStyle(.secondary) }
                else if certificates.isEmpty { Text("Certificate unavailable for this page.").foregroundStyle(.secondary) }
                else {
                    Button("Show Certificate…") { inspect(certificates) }
                        .controlSize(.regular)
                }
            }
        }.padding(16).frame(width:266,alignment:.leading).onAppear { load() }
    }
    private func load() {
        guard let container,let page=RTDevPage(container:container) else {loading=false;return}
        request=page
        page.request("Page.getFrameTree",params:[:]) { result in
            guard let tree=result?["frameTree"] as? [String:Any],
                  let frame=tree["frame"] as? [String:Any],
                  let url=frame["url"] as? String,let current=URL(string:url),
                  let address=URL(string:site.address),
                  current.host==address.host,current.scheme==address.scheme,current.port==address.port else {
                loading=false;return
            }
            if let kind=frame["secureContextType"] as? String {
                switch kind {
                case "Secure": context="Secure browser context"
                case "SecureLocalhost": context="Local development context"
                case "InsecureAncestor","InsecureScheme": context="Insecure browser context"
                default: break
                }
            }
            guard https,let origin=frame["securityOrigin"] as? String,
                  let parsed=URL(string:origin),parsed.scheme=="https",parsed.host==address.host,
                  (parsed.port ?? 443)==(address.port ?? 443) else {loading=false;return}
            page.request("Network.getCertificate",params:["origin":origin]) { reply in
                let chain=(reply?["tableNames"] ?? reply?["certificates"]) as? [String] ?? []
                certificates=chain.prefix(12).compactMap {
                    guard $0.count < 262144,let bytes=Data(base64Encoded:$0) else {return nil}
                    return SecCertificateCreateWithData(nil,bytes as CFData)
                }
                loading=false
            }
        }
    }
    @MainActor static func show(_ certificates:[SecCertificate],in window:NSWindow) {
        guard !certificates.isEmpty,let panel=SFCertificatePanel.shared() else {return}
        panel.beginSheet(for:window,modalDelegate:nil,didEnd:nil,contextInfo:nil,certificates:certificates,showGroup:true)
    }
}
