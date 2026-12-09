import Postbox

public struct NetworkEngineSettings: Codable, Equatable {
    public var engine: NetworkEngineKind
    
    /// FaDianBao uses MtProtoKit exclusively so private MTProto endpoints never hit external Rust web fallbacks.
    public static var defaultSettings: NetworkEngineSettings {
        return NetworkEngineSettings(engine: .mtProtoKit)
    }
    
    public init(engine: NetworkEngineKind) {
        self.engine = .mtProtoKit
    }
    
    public init(from decoder: Decoder) throws {
        let _ = try decoder.container(keyedBy: StringCodingKey.self)
        self.engine = .mtProtoKit
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        
        try container.encode(self.engine.rawValue, forKey: "engine_v2")
    }
}
