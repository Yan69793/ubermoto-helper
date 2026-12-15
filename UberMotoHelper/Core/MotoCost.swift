struct MotoCost {
    let variable: Double
    let full: Double

    static func calculate(gas: Double, efficiency: Double, km: Double, wear: [Double], fixed: [Double]) -> MotoCost? {
        guard [gas, efficiency, km].allSatisfy({ $0.isFinite && $0 > 0 }),
              (wear + fixed).allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let variable = gas / efficiency + wear.reduce(0, +) / km
        let full = variable + fixed.reduce(0, +) / km
        guard full.isFinite else { return nil }
        return MotoCost(variable: variable, full: full)
    }
}
