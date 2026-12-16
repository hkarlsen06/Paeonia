import PaeoniaCPace

// Test Swift's imported fixed-size C call, including autolinking via the module map.
func confirm(_ role: UInt8, with peer: [UInt8]?, verify: [UInt8]?) -> [UInt8] {
    let context = [UInt8](repeating: 1, count: 32)
    let password = Array("AB12YZ".utf8)
    let session = [UInt8](repeating: 2, count: 16)
    let random = [UInt8](repeating: role + 3, count: 64)
    var output = [UInt8](repeating: 0, count: 160)
    let status = paeonia_cpace_v1(role, context, password, session, random, peer, verify, &output)
    precondition(status == 1)
    return output
}

let offer = confirm(0, with: nil, verify: nil)
let reply = confirm(1, with: Array(offer.prefix(32)), verify: nil)
let joiner = confirm(0, with: Array(reply.prefix(32)), verify: Array(reply[32..<96]))
let inviter = confirm(1, with: Array(joiner.prefix(32)), verify: Array(joiner[32..<96]))
precondition(joiner.suffix(64) == inviter.suffix(64) && joiner.suffix(64).contains { $0 != 0 })
