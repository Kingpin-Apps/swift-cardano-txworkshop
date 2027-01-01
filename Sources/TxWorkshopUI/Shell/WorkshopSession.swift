import Foundation
import Observation
import TxWorkshopCore
import TxWorkshopEngine

/// What one document window shares between its sections: which section is
/// showing, a request to show an item in the CBOR explorer, and the latest
/// validation, whose findings the explorer marks.
@MainActor
@Observable
final class WorkshopSession {
    var selection: WorkshopSection? = .overview
    /// The window's fetching of chain data.
    let chainData = ChainDataRefresh()
    /// What reading the transaction into the Build form did not carry over
    /// as it was, shown on Build until dismissed.
    var importNotes: [RecipeImporter.ImportNote] = []
    /// A tree path the CBOR explorer should select next.
    var cborFocus: [Int]?
    /// A field path the CBOR explorer should select next, as validation
    /// writes it.
    var cborFieldFocus: String?
    /// What a validation judged. Its verdict holds only while the document
    /// still has the same transaction, chain data and network.
    struct ValidationSubject: Equatable {
        var transaction: Data?
        var chainContext: ChainContextSnapshot?
        var network: CardanoNetwork?

        init(_ content: TxDocumentContent) {
            transaction = content.transaction
            chainContext = content.chainContext
            network = content.network
        }
    }

    private var validation: ValidationOutcome?
    private var validated: ValidationSubject?

    func record(_ outcome: ValidationOutcome, for subject: ValidationSubject) {
        validation = outcome
        validated = subject
    }

    /// The latest validation, if it judged `content` as it is now.
    func validation(for content: TxDocumentContent) -> ValidationOutcome? {
        content.transaction != nil && ValidationSubject(content) == validated ? validation : nil
    }

    /// Opens the CBOR explorer at the item a validation finding is about.
    func show(fieldPath: String) {
        cborFieldFocus = fieldPath
        selection = .cbor
    }
}
