import Foundation

/// Which YouTube artist a kosher name really is, checked against each artist's own songs. Names many people share
/// ("Akiva", "Shmuel", "Levi") let unrelated singers through when only the name is compared.
/// kosher_ids.json: "names" = name -> approved artist IDs; "shared" = longer names that other artists also use;
/// "mistakable" = one-word names that must never be accepted without an ID; "works" = single songs and albums approved by
/// their own ID, for an artist with no YouTube page whose name others use (RSF: "Kaveh El Hashem").
public enum KosherIdentity {
    private struct File: Decodable { let names: [String: [String]]; let shared: [String]; let mistakable: [String]; let works: [String] }
    private static let file: File = {
        guard let url = Bundle.module.url(forResource: "kosher_ids", withExtension: "json"),
              let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: data)
        else { fatalError("ShirKosher: kosher_ids.json missing from the bundle") }
        return f
    }()
    public static let names: [String: [String]] = file.names
    public static let ids: Set<String> = Set(file.names.values.joined())
    static let works: Set<String> = Set(file.works)
    private static let shared: Set<String> = Set(file.shared)
    private static let mistakable: Set<String> = Set(file.mistakable)

    public static func isID(_ s: String) -> Bool { s.hasPrefix("UC") && s.utf8.count == 24 && !s.contains(" ") }
    static func needsID(_ n: String) -> Bool { !n.contains(" ") || shared.contains(n) }
    /// Distinctive enough ("zusha") to accept when YouTube writes the name with no link to the artist.
    static func unmistakable(_ n: String) -> Bool { names[n] != nil && !mistakable.contains(n) && !shared.contains(n) }
}
