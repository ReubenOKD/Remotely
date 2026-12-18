import Foundation

struct CastRequest {
    let offset: Int64
    let length: Int64
    let partial: Bool
    let head: Bool
    enum Rejection: Error { case path, range }
    static func parse(_ request: String, path: String, size: Int64) throws -> CastRequest {
        let lines = request.components(separatedBy:"\r\n")
        let parts = (lines.first ?? "").split(separator:" ")
        guard parts.count == 3, ["HEAD","GET"].contains(parts[0]), parts[1] == path, size > 0 else { throw Rejection.path }
        let head = parts[0] == "HEAD"
        guard let line = lines.first(where:{ $0.lowercased().hasPrefix("range:") }) else {
            return CastRequest(offset:0,length:size,partial:false,head:head)
        }
        let range = line.dropFirst(6).trimmingCharacters(in:.whitespaces).lowercased()
        let bounds = range.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
        guard range.hasPrefix("bytes="),bounds.count == 2 else { throw Rejection.range }
        if bounds[0].isEmpty {
            guard let n = Int64(bounds[1]), n > 0 else { throw Rejection.range }
            return CastRequest(offset:size-min(n,size),length:min(n,size),partial:true,head:head)
        }
        guard let start = Int64(bounds[0]), start >= 0, start < size,
              let end = bounds[1].isEmpty ? size-1 : Int64(bounds[1]), end >= start else { throw Rejection.range }
        return CastRequest(offset:start,length:min(end,size-1)-start+1,partial:true,head:head)
    }
}
