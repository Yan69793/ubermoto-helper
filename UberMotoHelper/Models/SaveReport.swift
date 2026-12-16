import Foundation
import SwiftData

extension ModelContext {
    /// Grava e conta a falha no diagnóstico. `try? save()` engolia o erro e a tela dizia que tinha salvado.
    @discardableResult
    func saveReporting(_ what: String) -> Bool {
        do {
            try save()
            return true
        } catch {
            let failure = error as NSError
            MetricsStore.shared.record(.saveFailure(what + " " + MapLookupOutcome.label(domain: failure.domain, code: failure.code)))
            return false
        }
    }
}
