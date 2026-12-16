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

    /// Aplica `change` e grava. Se o banco recusar, desfaz só `change`: o que já estava pendente é gravado antes, e se
    /// nem isso passar, nada novo é tocado. O contexto é o mesmo das ofertas, e um `rollback` solto as levaria junto.
    @discardableResult
    func saveOrUndo(_ what: String, _ change: () -> Void) -> Bool {
        if hasChanges, !saveReporting(what + ", pendência anterior") { return false }
        change()
        guard saveReporting(what) else {
            rollback()
            return false
        }
        return true
    }
}
