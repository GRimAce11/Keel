//
//  HTTPMethod.swift
//  __PROJECT_NAME__
//

import Foundation

enum HTTPMethod: String, Sendable {
    case GET
    case POST
    case PUT
    case PATCH
    case DELETE

    /// Whether sending the request twice leaves the server as sending it once
    /// would (RFC 9110). `POST` and `PATCH` make no such promise.
    var isIdempotent: Bool {
        switch self {
        case .GET, .PUT, .DELETE: return true
        case .POST, .PATCH: return false
        }
    }
}
