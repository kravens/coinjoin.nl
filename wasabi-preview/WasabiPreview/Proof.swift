import SwiftUI

// Proof of address ownership: an exchange may ask (EU Transfer of Funds Regulation) to show that the address a deposit
// came from is yours. Wasabi's RPC cannot sign a message, so the proof is a picture of the wallet: the address, the
// coins it held and the transaction that spent them. Opened from a transaction's "Spent from" rows.
struct AddressProof: Hashable {
    let item: HistoryItem
    let address: String
}

extension Mirror {
    // The wallet's own coins a transaction spent (listcoins' spentBy), one group per address, in listcoins' order.
    func spentFrom(_ tx: String) -> [(address: String, coins: [Coin])] {
        let spent = allCoins.filter { $0.spentBy == tx }
        var seen = Set<String>()
        return spent.filter { seen.insert($0.address).inserted }.map { first in (first.address, spent.filter { $0.address == first.address }) }
    }
}

struct AddressProofView: View {
    let mirror: Mirror
    let proof: AddressProof
    @State private var copied = false

    var body: some View {
        let card = ProofCard(mirror: mirror, proof: proof)
        let image = card.image
        ScrollView {
            VStack(spacing: 16) {
                // The same card that goes into the picture, so what is on screen is what gets sent.
                card.clipShape(.rect(cornerRadius: 15))
                HStack(spacing: 12) {
                    if let image {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("Address proof", image: Image(uiImage: image))) {
                            Label { Text("Save or share") } icon: { Icon(.share) }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        Button {
                            UIPasteboard.general.image = image
                            copied = true
                        } label: {
                            Label { Text(copied ? "Copied" : "Copy picture") } icon: { Icon(copied ? .check : .copy) }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .sensoryFeedback(.success, trigger: copied) { _, now in now }
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                .controlSize(.large)
                CopyButton("Copy address", text: proof.address)
                Text("The picture shows the full address and amounts, also in discreet mode. Saved to Photos it may sync to iCloud.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(16)
        }
        .readableWidth(520)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Address proof")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// A white, document-like card: readable on any theme and in an exchange's review tool. Full values, never masked.
struct ProofCard: View {
    let mirror: Mirror
    let proof: AddressProof

    var body: some View {
        let item = proof.item
        let coins = mirror.allCoins.filter { $0.spentBy == item.tx && $0.address == proof.address }
        let total = coins.reduce(0) { $0 + $1.amount }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                WasabiLogo().frame(height: 26)
                Spacer()
                Text("Address proof").font(.headline)
            }
            field("Wallet", "\(mirror.wallet ?? "Wasabi") in Wasabi Wallet" + (mirror.status.map { $0.network == "Main" ? "" : ", \($0.network)" } ?? ""))
            VStack(alignment: .leading, spacing: 4) {
                Text("Address this transaction spent from").font(.caption).foregroundStyle(.secondary)
                Text(Mirror.groups(proof.address)).font(.title3.monospaced().weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(coins.count == 1 ? "Coin on this address before spending" : "\(coins.count) coins on this address before spending").font(.caption).foregroundStyle(.secondary)
                ForEach(coins) { coin in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(coin.txid.prefix(8))…\(coin.txid.suffix(8)):\(coin.index)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Text(Bitcoin.btc(coin.amount) + " BTC").monospacedDigit()
                    }
                }
                if coins.count > 1 {
                    HStack {
                        Text("Total").bold()
                        Spacer()
                        Text(Bitcoin.btc(total) + " BTC").monospacedDigit().bold()
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Spent in transaction").font(.caption).foregroundStyle(.secondary)
                Text(item.tx.map(String.init).joined(separator: "\u{200B}")).font(.caption.monospaced()) // breaks anywhere, never with a hyphen.fixedSize(horizontal: false, vertical: true)
                Text("\(item.datetime.formatted(date: .long, time: .shortened)), \(item.pending ? "pending in the mempool" : "block \(item.height)")")
                    .font(.caption)
            }
            Text("Shown by Wasabi Preview Mobile on \(Date.now.formatted(date: .long, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.black)
        .background(.white)
        .environment(\.colorScheme, .light)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
        }
    }

    // A phone-width picture at 3x, sharp enough to read every character of the address.
    @MainActor var image: UIImage? {
        let renderer = ImageRenderer(content: frame(width: 400))
        renderer.scale = 3
        return renderer.uiImage
    }
}
