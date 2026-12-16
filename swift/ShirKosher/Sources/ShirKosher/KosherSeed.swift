import Foundation

/// Instant seed list (Mostly Music catalog). Generated from the Kotlin app's KosherSeed.kt by
/// Tools/gen_seed.py into Resources/kosher_seed.json; do not edit by hand.
public enum KosherSeed {
    private struct Seed: Decodable { let artists: [String]; let female: [String] }

    private static let seed: Seed = {
        guard let url = Bundle.module.url(forResource: "kosher_seed", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(Seed.self, from: data)
        else { fatalError("ShirKosher: kosher_seed.json missing from the bundle") }
        return s
    }()

    public static var artists: [String] { seed.artists }
    public static var female: [String] { seed.female }
}
