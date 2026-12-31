//
//  tokenize.swift
//  munki
//
//  Created by Greg Neagle on 5/30/25.
//  Copyright 2025-2026 The Munki Project. All rights reserved.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//       https://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

/// Error thrown by `tokenizeStrict` when a line can't be parsed
struct TokenizeError: Error, CustomStringConvertible {
    let description: String
}

/// Parses a string into tokens the way shells do:
/// - tokens are separated by unquoted spaces or tabs
/// - outside of quotes, '\' escapes the next character
/// - inside single quotes everything is literal
/// - inside double quotes, '\' only escapes '"' and '\'
/// - quoted and unquoted text that's directly adjacent is part of the same token,
///   and an empty quoted string ("") yields an empty token
/// Returns the tokens, plus whether the line ended inside a quote or after a trailing '\'
private func parseTokens(_ input: String) -> (tokens: [String], incomplete: Bool) {
    var tokens = [String]()
    var currentToken = ""
    var inToken = false // true if we've seen anything for the current token, even an empty quote
    var escaping = false
    var quote: Character?

    for char in input {
        if escaping {
            escaping = false
            if quote != nil, char != "\"", char != "\\" {
                // inside double quotes a backslash before any other character is literal
                currentToken.append("\\")
            }
            currentToken.append(char)
            continue
        }
        if let openQuote = quote {
            if char == openQuote {
                quote = nil
            } else if char == "\\", openQuote == "\"" {
                escaping = true
            } else {
                currentToken.append(char)
            }
            continue
        }
        switch char {
        case "\\":
            escaping = true
            inToken = true
        case "\"", "'":
            quote = char
            inToken = true
        case " ", "\t":
            if inToken {
                tokens.append(currentToken)
                currentToken = ""
                inToken = false
            }
        default:
            currentToken.append(char)
            inToken = true
        }
    }
    let incomplete = escaping || quote != nil
    if inToken, !incomplete {
        tokens.append(currentToken)
    }
    return (tokens, incomplete)
}

/// Parses a string into shell-like tokens (see `parseTokens`).
/// Lenient: an unterminated quote or trailing backslash causes the incomplete final token
/// to be dropped. Suitable for tab completion, where the line is by definition often partial.
func tokenize(_ input: String) -> [String] {
    return parseTokens(input).tokens
}

/// Like `tokenize`, but throws if the line ends inside a quote or with a trailing backslash
func tokenizeStrict(_ input: String) throws -> [String] {
    let (tokens, incomplete) = parseTokens(input)
    if incomplete {
        throw TokenizeError(description: "Unterminated quote or escape in command line")
    }
    return tokens
}

/// Tokenizes the part of a line that's before the cursor, for tab completion.
/// Returns the completed tokens, plus the index of the token being completed
/// (which equals `tokens.count` if that token is new or still being typed inside an open quote,
/// and `tokens.count - 1` if the cursor is at the end of an already-complete token).
func tokenizeForCompletion(_ input: String) -> (tokens: [String], editIndex: Int) {
    let (tokens, incomplete) = parseTokens(input)
    if incomplete || input.isEmpty || input.last == " " || input.last == "\t" {
        return (tokens, tokens.count)
    }
    return (tokens, tokens.count - 1)
}
