import BitcoinCore
import BitcoinKit
import HdWalletKit
import HsCryptoKit
import XCTest

final class ExternalSignerTests: XCTestCase {
    private static let words = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about".components(separatedBy: " ")
    private static let recipient = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"

    /// First receive address (m/purpose'/0'/0'/0/0) of the mnemonic above, from the test vectors of BIP44/49/84/86
    private static let firstAddresses: [(purpose: Purpose, address: String)] = [
        (.bip44, "1LqBGSKuX5yYUonjxT5qGfpUsXKYYWeabA"),
        (.bip49, "37VucYSaXLCAsxYyAPfbSi9eh4iEcbShgf"),
        (.bip84, "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"),
        (.bip86, "bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr"),
    ]

    private let seed = Mnemonic.seed(mnemonic: ExternalSignerTests.words)!
    private let seedPath: SeedPath = DeprecatedSeedPath()
    private var walletIds = [String]()

    override func tearDownWithError() throws {
        let directory = try DirectoryHelper.directoryURL(for: "BitcoinKit")
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where walletIds.contains(where: { url.lastPathComponent.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: url)
        }
        walletIds = []
    }

    func testFirstAddressFromAccountPublicKey() throws {
        for (purpose, address) in Self.firstAddresses {
            let accountPublicKey = try XCTUnwrap(PublicKeySource(seed: seed, purpose: purpose).accountPublicKey(account: 0))

            XCTAssertEqual(try Kit.firstAddress(accountPublicKey: accountPublicKey, purpose: purpose).stringValue, address, "\(purpose)")
            XCTAssertEqual(try Kit.firstAddress(seed: seed, purpose: purpose).stringValue, address, "\(purpose)")
        }
    }

    func testFirstAddressRefusesAKeyThatIsNotAccountLevel() {
        let masterPublicKey = hdWallet(seed: seed, purpose: .bip84).masterKey.publicKey()

        XCTAssertThrowsError(try Kit.firstAddress(accountPublicKey: masterPublicKey, purpose: .bip84)) {
            XCTAssertEqual($0 as? BitcoinCore.PublicKeySourceError, .invalidAccountPublicKey(account: 0))
        }
    }

    func testKitFromPublicKeySourceHasTheKeysAndAddressesOfTheSeedKit() throws {
        for (purpose, address) in Self.firstAddresses {
            let seedWalletId = newWalletId()
            let sourceWalletId = newWalletId()
            let seedKit = try seedPath.kit(seed: seed, purpose: purpose, walletId: seedWalletId)
            let sourceKit = try Kit(publicKeySource: PublicKeySource(seed: seed, purpose: purpose), inputSigner: nil, purpose: purpose, walletId: sourceWalletId, confirmationsThreshold: 1, logger: nil)

            XCTAssertEqual(sourceKit.receiveAddress(), address, "\(purpose)")
            XCTAssertEqual(seedKit.receiveAddress(), address, "\(purpose)")
            XCTAssertEqual(try sourceKit.changePublicKey().raw, try seedKit.changePublicKey().raw, "\(purpose)")
            XCTAssertTrue(sourceKit.watchAccount)

            // every key the kit derived and stored: both chains of every discovered account
            let seedKeys = try storage(walletId: seedWalletId).publicKeys().sorted { $0.path < $1.path }
            let sourceKeys = try storage(walletId: sourceWalletId).publicKeys().sorted { $0.path < $1.path }

            XCTAssertGreaterThanOrEqual(seedKeys.count, 40, "\(purpose)")
            XCTAssertEqual(sourceKeys.map(\.path), seedKeys.map(\.path), "\(purpose)")
            XCTAssertEqual(sourceKeys.map(\.raw), seedKeys.map(\.raw), "\(purpose)")
            XCTAssertEqual(sourceKeys.map(\.convertedForP2tr), seedKeys.map(\.convertedForP2tr), "\(purpose)")
        }
    }

    func testKitWithInputSignerOpensTheSeedKitDatabaseAndSignsTheSameTransaction() async throws {
        for (purpose, _) in Self.firstAddresses {
            let walletId = newWalletId()

            var seedKit: Kit? = try seedPath.kit(seed: seed, purpose: purpose, walletId: walletId)
            try fund(kit: XCTUnwrap(seedKit), purpose: purpose, walletId: walletId)
            let seedTransaction = try seedPath.signedTransaction(kit: XCTUnwrap(seedKit), params: Self.sendParameters())
            seedKit = nil

            let signer = InputSigner(seed: seed, purpose: purpose)
            let kit = try Kit(publicKeySource: PublicKeySource(seed: seed, purpose: purpose), inputSigner: signer, purpose: purpose, walletId: walletId, confirmationsThreshold: 1, logger: nil)

            // the outputs stored through the seed kit are there: it is the same database
            XCTAssertFalse(kit.watchAccount)
            XCTAssertEqual(kit.balance.spendable, 200_000, "\(purpose)")
            XCTAssertEqual(try kit.unspentOutputs(filters: UtxoFilters()).count, 2, "\(purpose)")

            let transaction = try await kit.signedTransaction(params: Self.sendParameters())

            XCTAssertEqual(seedTransaction.inputs.count, 2, "\(purpose)")
            XCTAssertEqual(TransactionSerializer.serialize(transaction: transaction), TransactionSerializer.serialize(transaction: seedTransaction), "\(purpose)")
            XCTAssertEqual(transaction.header.dataHash, seedTransaction.header.dataHash, "\(purpose)")

            // one call for the transaction, with a request for the receive key and one for the change key
            XCTAssertEqual(signer.calls.count, 1, "\(purpose)")
            XCTAssertEqual(Set(signer.calls.first?.map(\.external) ?? []), [true, false], "\(purpose)")
            XCTAssertEqual(Set(signer.calls.first?.map(\.scheme) ?? []), [purpose == .bip86 ? .schnorrTaprootKeyPath : .ecdsa], "\(purpose)")

            XCTAssertThrowsError(try seedPath.signedTransaction(kit: kit, params: Self.sendParameters())) {
                XCTAssertEqual($0 as? BitcoinCore.SendError, .asyncSignerRequired)
            }
        }
    }

    func testKitFromAccountPublicKeyWithInputSignerSignsTheSameTransaction() async throws {
        let purpose = Purpose.bip84
        let walletId = newWalletId()

        // the reference is a kit of the same account-level key, private: both are single-account wallets
        let accountPrivateKey = try hdWallet(seed: seed, purpose: purpose).privateKey(account: 0)
        var privateKeyKit: Kit? = try Kit(extendedKey: .private(key: accountPrivateKey), purpose: purpose, walletId: walletId, confirmationsThreshold: 1, logger: nil)
        try fund(kit: XCTUnwrap(privateKeyKit), purpose: purpose, walletId: walletId)
        let privateKeyTransaction = try seedPath.signedTransaction(kit: XCTUnwrap(privateKeyKit), params: Self.sendParameters())
        privateKeyKit = nil

        let accountPublicKey = accountPrivateKey.publicKey()
        let kit = try Kit(extendedKey: .public(key: accountPublicKey), inputSigner: InputSigner(seed: seed, purpose: purpose), purpose: purpose, walletId: walletId, confirmationsThreshold: 1, logger: nil)

        let transaction = try await kit.signedTransaction(params: Self.sendParameters())

        XCTAssertFalse(kit.watchAccount)
        XCTAssertEqual(TransactionSerializer.serialize(transaction: transaction), TransactionSerializer.serialize(transaction: privateKeyTransaction))
    }
}

extension ExternalSignerTests {
    private static func sendParameters() -> SendParameters {
        SendParameters(address: recipient, value: 150_000, feeRate: 5, sortType: .bip69)
    }

    private func newWalletId() -> String {
        let walletId = UUID().uuidString
        walletIds.append(walletId)
        return walletId
    }

    private func storage(walletId: String) throws -> GrdbStorage {
        let directory = try DirectoryHelper.directoryURL(for: "BitcoinKit")
        let url = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first {
            $0.lastPathComponent.hasPrefix(walletId) && $0.lastPathComponent.hasSuffix("-api")
        })

        return try GrdbStorage(databaseFilePath: url.path)
    }

    /// Stores a confirmed transaction that pays 100 000 sat to the first receive key and 100 000 sat to the first change key.
    private func fund(kit: Kit, purpose: Purpose, walletId: String) throws {
        let storage = try storage(walletId: walletId)
        let scriptType: ScriptType
        switch purpose {
        case .bip44: scriptType = .p2pkh
        case .bip49: scriptType = .p2wpkhSh
        case .bip84: scriptType = .p2wpkh
        case .bip86: scriptType = .p2tr
        }

        let outputs = try [kit.receivePublicKey(), kit.changePublicKey()].enumerated().map { index, publicKey in
            let address = try kit.bitcoinCore.address(from: publicKey)
            return Output(withValue: 100_000, index: index, lockingScript: address.lockingScript, type: scriptType, address: address.stringValue, lockingScriptPayload: address.lockingScriptPayload, publicKey: publicKey)
        }

        let header = Transaction(version: 1, lockTime: 0, timestamp: 1_700_000_000)
        header.blockHash = try XCTUnwrap(storage.lastBlock).headerHash
        header.isMine = true

        try storage.add(transaction: FullTransaction(header: header, inputs: [], outputs: outputs))
    }
}

/// The seed initializer and the synchronous signing are deprecated; they are reached through a protocol so that the reference path compiles without warnings.
private protocol SeedPath {
    func kit(seed: Data, purpose: Purpose, walletId: String) throws -> Kit
    func signedTransaction(kit: Kit, params: SendParameters) throws -> FullTransaction
}

private struct DeprecatedSeedPath: SeedPath {
    @available(*, deprecated)
    func kit(seed: Data, purpose: Purpose, walletId: String) throws -> Kit {
        try Kit(seed: seed, purpose: purpose, walletId: walletId, confirmationsThreshold: 1, logger: nil)
    }

    @available(*, deprecated)
    func signedTransaction(kit: Kit, params: SendParameters) throws -> FullTransaction {
        try kit.signedTransaction(params: params)
    }
}

private func hdWallet(seed: Data, purpose: Purpose) -> HDWallet {
    HDWallet(seed: seed, coinType: 0, xPrivKey: HDExtendedKeyVersion.xprv.rawValue, purpose: purpose)
}

/// What the app provides: the account-level extended public keys, derived outside the kit.
private final class PublicKeySource: IHDPublicKeySource, @unchecked Sendable {
    private let keys: [HDPublicKey]

    init(seed: Data, purpose: Purpose, accounts: Int = 10) throws {
        let wallet = hdWallet(seed: seed, purpose: purpose)
        keys = try (0 ..< accounts).map { try wallet.privateKey(account: $0).publicKey() }
    }

    func accountPublicKey(account: Int) -> HDPublicKey? {
        keys.indices.contains(account) ? keys[account] : nil
    }

    func requestAccountPublicKey(account _: Int) {}
}

/// What the app provides: signatures made outside the kit, with the key at the path the request names.
private final class InputSigner: ITransactionInputSigner, @unchecked Sendable {
    private let wallet: HDWallet
    private let lock = NSLock()
    private var _calls = [[InputSigningRequest]]()

    init(seed: Data, purpose: Purpose) {
        wallet = hdWallet(seed: seed, purpose: purpose)
    }

    var calls: [[InputSigningRequest]] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func sign(_ requests: [InputSigningRequest]) async throws -> [Data] {
        record(requests)

        return try requests.map { request in
            let privateKey = try wallet.privateKey(account: request.account, index: request.index, chain: request.external ? .external : .internal).raw

            switch request.scheme {
            case .ecdsa: return try Crypto.sign(data: request.digest, privateKey: privateKey, compact: true)
            case .schnorrTaprootKeyPath: return try SchnorrHelper.sign(data: request.digest, privateKey: privateKey, publicKey: request.publicKey)
            }
        }
    }

    private func record(_ requests: [InputSigningRequest]) {
        lock.lock()
        defer { lock.unlock() }
        _calls.append(requests)
    }
}
