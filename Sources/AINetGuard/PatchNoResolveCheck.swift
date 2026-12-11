import Foundation

/// L-113: 给 [Rule] 段补 no-resolve。放在 SelfTest.swift 之外，避免反假绿验收把
/// 「引用新 API」当成编译失败（STD-10 要求旧代码上必须是行为 FAIL，而不是编不过）。
enum PatchNoResolveCheck {
    static func run() -> Bool {
        var ok = true
        func expect(_ label: String, _ cond: Bool) {
            if cond { print("PASS [patch-no-resolve:\(label)]") } else { print("FAIL [patch-no-resolve:\(label)]"); ok = false }
        }
        let sample = """
        [General]
        dns-direct-system = true
        [Rule]
        DOMAIN-SUFFIX,openai.com,PROXY
        IP-CIDR,139.159.32.0/22,DIRECT
        GEOIP,CN,DIRECT,no-resolve
        # IP-CIDR,1.2.3.4/32,DIRECT
        IP-CIDR6,2400::/16,DIRECT
        FINAL,PROXY
        """
        let r = RuleGenerator.patchNoResolve(confText: sample)
        let inLines = sample.components(separatedBy: "\n")
        let outLines = r.patched.components(separatedBy: "\n")
        expect("changedCount=2", r.changedCount == 2)
        expect("line-count-unchanged", inLines.count == outLines.count)
        expect("general-untouched", outLines[0] == "[General]" && outLines[1] == "dns-direct-system = true")
        expect("domain-untouched", outLines[3] == "DOMAIN-SUFFIX,openai.com,PROXY")
        expect("ipcidr-patched", outLines[4] == "IP-CIDR,139.159.32.0/22,DIRECT,no-resolve")
        expect("geoip-already", outLines[5] == "GEOIP,CN,DIRECT,no-resolve")
        expect("comment-untouched", outLines[6] == "# IP-CIDR,1.2.3.4/32,DIRECT")
        expect("ipcidr6-patched", outLines[7] == "IP-CIDR6,2400::/16,DIRECT,no-resolve")
        expect("final-untouched", outLines[8] == "FINAL,PROXY")
        let mixed = "[Rule]\nip-cidr,1.2.3.0/24,DIRECT\nIP-ASN,64512,DIRECT,no-resolve\nGEOIP,LAN,DIRECT\n[Host]\nIP-CIDR,9.9.9.0/24,DIRECT\n"
        let r2 = RuleGenerator.patchNoResolve(confText: mixed)
        expect("case-insensitive+host-section-untouched", r2.changedCount == 2 && r2.patched.components(separatedBy: "\n").count == mixed.components(separatedBy: "\n").count)
        let crlf = sample.replacingOccurrences(of: "\n", with: "\r\n")
        let r3 = RuleGenerator.patchNoResolve(confText: crlf)
        expect("crlf-changed", r3.changedCount == 2 && r3.patched.contains("\r\n") && !r3.patched.contains("\r,no-resolve") && r3.patched.contains("DIRECT,no-resolve\r\n"))
        let safe = DNSLeakProbeResult(status: .safe, resolverIP: "1.1.1.1", resolverGeo: "Taiwan - Google", ednsIP: nil, ednsGeo: nil, detail: "ok", checkedAt: Date())
        let ednsOnly = DNSLeakProbeResult(status: .leaked, resolverIP: "8.8.8.8", resolverGeo: "United States", ednsIP: "223.5.5.5", ednsGeo: "China - AliDNS", detail: "检测到国内 DNS", checkedAt: Date())
        let merged = SystemCollectors.aggregateChannel([safe, ednsOnly])
        expect("edns-only-not-hidden", merged?.status == .leaked && merged?.resolverIP == "8.8.8.8" && merged?.resolverGeo == "United States")
        return ok
    }
}
