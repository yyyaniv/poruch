#if os(macOS)
import Foundation
import Security
import Testing
@testable import PoruchCore

@Test func exactCertificateAndHostnameRequiredForLocalTLS() throws {
    let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    defer {try? FileManager.default.removeItem(at:directory)}
    func certificate(_ name:String)throws->Data {
        let config=directory.appendingPathComponent(name+".cnf")
        try "[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=Poruch Test\n[ext]\nsubjectAltName=DNS:stand.test\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n".write(to:config,atomically:true,encoding:.utf8)
        let process=Process();process.executableURL=URL(fileURLWithPath:"/usr/bin/openssl")
        process.arguments=["req","-x509","-newkey","rsa:2048","-nodes","-days","1","-keyout",directory.appendingPathComponent(name+".key").path,"-outform","DER","-out",directory.appendingPathComponent(name+".der").path,"-config",config.path]
        process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
        try process.run();process.waitUntilExit();#expect(process.terminationStatus == 0)
        return try Data(contentsOf:directory.appendingPathComponent(name+".der"))
    }
    let leaf=try certificate("one"),other=try certificate("two")
    func trust()throws->SecTrust {
        let cert=try #require(SecCertificateCreateWithData(nil,leaf as CFData))
        var value:SecTrust?;#expect(SecTrustCreateWithCertificates(cert,SecPolicyCreateSSL(true,"stand.test" as CFString),&value) == errSecSuccess)
        return try #require(value)
    }
    #expect(PinnedCertificateTrust.evaluate(try trust(),certificate:leaf,hostname:"stand.test"))
    #expect(!PinnedCertificateTrust.evaluate(try trust(),certificate:other,hostname:"stand.test"))
    #expect(!PinnedCertificateTrust.evaluate(try trust(),certificate:leaf,hostname:"wrong.test"))
}
#endif
