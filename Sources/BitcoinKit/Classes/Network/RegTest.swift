import BitcoinCore
import Foundation

class RegTest: INetwork {
    let bundleName = "BitcoinKit"

    let pubKeyHash: UInt8 = 0x6F
    let privateKey: UInt8 = 0xEF
    let scriptHash: UInt8 = 0xC4
    let bech32PrefixPattern: String = "bcrt"
    let xPubKey: UInt32 = 0x0435_87CF
    let xPrivKey: UInt32 = 0x0435_8394
    let magic: UInt32 = 0xFABF_B5DA
    let port = 18444
    let coinType: UInt32 = 1
    let sigHash: SigHashType = .bitcoinAll
    var syncableFromApi: Bool = false
    var blockchairChainId: String = ""

    let dnsSeeds = [
        "btc-regtest.horizontalsystems.xyz",
        "btc01-regtest.horizontalsystems.xyz",
        "btc02-regtest.horizontalsystems.xyz",
        "btc03-regtest.horizontalsystems.xyz",
    ]

    let dustRelayTxFee = 3000 // https://github.com/bitcoin/bitcoin/blob/c536dfbcb00fb15963bf5d507b7017c241718bf6/src/policy/policy.h#L50

    // There is no checkpoint resource for regtest: every regtest chain starts at the same genesis block (Bitcoin Core `CRegTestParams`).
    var bip44Checkpoint: Checkpoint {
        Self.genesisCheckpoint
    }

    var lastCheckpoint: Checkpoint {
        Self.genesisCheckpoint
    }

    /// Built on each access, so no Block instance is shared between callers.
    private static var genesisCheckpoint: Checkpoint {
        Checkpoint(
            block: Block(
                withHeader: BlockHeader(
                    version: 1,
                    headerHash: genesisHash,
                    previousBlockHeaderHash: Data(repeating: 0, count: 32),
                    merkleRoot: genesisMerkleRoot,
                    timestamp: 1_296_688_602,
                    bits: 0x207F_FFFF,
                    nonce: 2
                ),
                height: 0
            ),
            additionalBlocks: []
        )
    }

    // Hashes in internal (little-endian) byte order, as the storage keeps them

    // 0f9188f13cb7b2c71f2a335e3a4fc328bf5beb436012afca590b1a11466e2206
    private static let genesisHash = Data([
        0x06, 0x22, 0x6E, 0x46, 0x11, 0x1A, 0x0B, 0x59,
        0xCA, 0xAF, 0x12, 0x60, 0x43, 0xEB, 0x5B, 0xBF,
        0x28, 0xC3, 0x4F, 0x3A, 0x5E, 0x33, 0x2A, 0x1F,
        0xC7, 0xB2, 0xB7, 0x3C, 0xF1, 0x88, 0x91, 0x0F,
    ])

    // 4a5e1e4baab89f3a32518a88c31bc87f618f76673e2cc77ab2127b7afdeda33b
    private static let genesisMerkleRoot = Data([
        0x3B, 0xA3, 0xED, 0xFD, 0x7A, 0x7B, 0x12, 0xB2,
        0x7A, 0xC7, 0x2C, 0x3E, 0x67, 0x76, 0x8F, 0x61,
        0x7F, 0xC8, 0x1B, 0xC3, 0x88, 0x8A, 0x51, 0x32,
        0x3A, 0x9F, 0xB8, 0xAA, 0x4B, 0x1E, 0x5E, 0x4A,
    ])
}
