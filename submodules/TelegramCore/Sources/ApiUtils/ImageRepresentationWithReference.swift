import Foundation
import Postbox

public struct ImageRepresentationWithReference: Equatable {
    public let representation: TelegramMediaImageRepresentation
    public let reference: MediaResourceReference
    
    public init(representation: TelegramMediaImageRepresentation, reference: MediaResourceReference) {
        self.representation = representation
        self.reference = reference
    }
}


public struct VideoRepresentationWithReference: Equatable {
    public let representation: TelegramMediaImage.VideoRepresentation
    public let reference: MediaResourceReference
    
    public init(representation: TelegramMediaImage.VideoRepresentation, reference: MediaResourceReference) {
        self.representation = representation
        self.reference = reference
    }
}

public func preferredProfileVideoRepresentation(_ videoRepresentations: [VideoRepresentationWithReference]) -> VideoRepresentationWithReference? {
    guard !videoRepresentations.isEmpty else {
        return nil
    }
    let fullCandidates = videoRepresentations.filter { item in
        if let resource = item.representation.resource as? CloudPhotoSizeMediaResource {
            let spec = resource.sizeSpec.lowercased()
            return spec == "u" || spec == "v"
        }
        return false
    }
    let pool = fullCandidates.isEmpty ? videoRepresentations : fullCandidates
    var best = pool[0]
    var bestArea = Int64(best.representation.dimensions.width) * Int64(best.representation.dimensions.height)
    for item in pool.dropFirst() {
        let area = Int64(item.representation.dimensions.width) * Int64(item.representation.dimensions.height)
        if area > bestArea {
            best = item
            bestArea = area
        } else if area == bestArea, (item.representation.resource.size ?? 0) > (best.representation.resource.size ?? 0) {
            best = item
        }
    }
    return best
}
