import XCTest
@testable import BelloBox

/// Tokens made with Node's crypto module, so another implementation signed them.
final class JWTSignatureTests: XCTestCase {
    private static let samples: [String: (token: String, keys: [String])] = [
        "RS256": ("eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6ImstUlMyNTYifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.SsS2fWXBRrXP7f1PJOciFjMyH8_iwo8ekmZ3yJK7Zx-fHCtrlsWwSuWwSYRP719bWgLOj262iqoW4ZL51muUPVL19_ySigM5HUnrTKgHOYVY7WkhtuUXXagxiPaSCPl5jlpggzktYDMkvNIwFmTTp4SXfH0HjMnOVoXRg9dAavorrI2fCJ1rbsdDmK27uVOpvdeOTEbO_Iyol8bNLViHutWVBMgo7QDgH0R_WCGzd7GaJe_DEyb-0e-DrWrvqn90u3e9csq_BX4Os6wBS4DwvErlFgXyEVSR7mp9-byduFvJPTlw1XcWfbsYp3CQVnHVeZVJohk6yGnFdH_0CZEfSQ", ["-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA6CPtf2WHdzbO0MQctWKK\n7FB7xVlWSik0O1GtODNzJz2GBu/9vKj5cTWFKavvZJgu334HBxFIe3Froxtr0Pm1\nmLS4gWxHOYvJFT19bmyd2r2nRx96RxzEzp9Ygq0uCnNvQ4nYnX0+nGh815jqR+YE\ncEGoLy6u/RJAhi5J9mXyZ5CiWjGToawcapt4uNvm7/IWFj7ZdLZq3HdBPTRh6Jb7\nKJRGVgKZZ9QGQGTfZiSqGhBAivDiDa/6u+NKoMtDSfkapI4QojNMzQkK2WV1QE2A\nDVJHQSr5KC+yngL+gPExnqLfh5Ac8fS1+02KjFQJmh4vR2xC7gU7cubFO5JSBcsu\nTQIDAQAB\n-----END PUBLIC KEY-----\n", "{\"kty\":\"RSA\",\"n\":\"6CPtf2WHdzbO0MQctWKK7FB7xVlWSik0O1GtODNzJz2GBu_9vKj5cTWFKavvZJgu334HBxFIe3Froxtr0Pm1mLS4gWxHOYvJFT19bmyd2r2nRx96RxzEzp9Ygq0uCnNvQ4nYnX0-nGh815jqR-YEcEGoLy6u_RJAhi5J9mXyZ5CiWjGToawcapt4uNvm7_IWFj7ZdLZq3HdBPTRh6Jb7KJRGVgKZZ9QGQGTfZiSqGhBAivDiDa_6u-NKoMtDSfkapI4QojNMzQkK2WV1QE2ADVJHQSr5KC-yngL-gPExnqLfh5Ac8fS1-02KjFQJmh4vR2xC7gU7cubFO5JSBcsuTQ\",\"e\":\"AQAB\",\"kid\":\"k-RS256\"}", "-----BEGIN RSA PUBLIC KEY-----\nMIIBCgKCAQEA6CPtf2WHdzbO0MQctWKK7FB7xVlWSik0O1GtODNzJz2GBu/9vKj5\ncTWFKavvZJgu334HBxFIe3Froxtr0Pm1mLS4gWxHOYvJFT19bmyd2r2nRx96RxzE\nzp9Ygq0uCnNvQ4nYnX0+nGh815jqR+YEcEGoLy6u/RJAhi5J9mXyZ5CiWjGToawc\napt4uNvm7/IWFj7ZdLZq3HdBPTRh6Jb7KJRGVgKZZ9QGQGTfZiSqGhBAivDiDa/6\nu+NKoMtDSfkapI4QojNMzQkK2WV1QE2ADVJHQSr5KC+yngL+gPExnqLfh5Ac8fS1\n+02KjFQJmh4vR2xC7gU7cubFO5JSBcsuTQIDAQAB\n-----END RSA PUBLIC KEY-----\n", "-----BEGIN CERTIFICATE-----\nMIIDDTCCAfWgAwIBAgIUb63t9OUbZpg+BSn0KmXsGqiNTscwDQYJKoZIhvcNAQEL\nBQAwFjEUMBIGA1UEAwwLZXhhbXBsZS5jb20wHhcNMjYxMjI1MDI0NDMxWhcNMzYx\nMjIyMDI0NDMxWjAWMRQwEgYDVQQDDAtleGFtcGxlLmNvbTCCASIwDQYJKoZIhvcN\nAQEBBQADggEPADCCAQoCggEBAOgj7X9lh3c2ztDEHLViiuxQe8VZVkopNDtRrTgz\ncyc9hgbv/byo+XE1hSmr72SYLt9+BwcRSHtxa6Mba9D5tZi0uIFsRzmLyRU9fW5s\nndq9p0cfekccxM6fWIKtLgpzb0OJ2J19PpxofNeY6kfmBHBBqC8urv0SQIYuSfZl\n8meQoloxk6GsHGqbeLjb5u/yFhY+2XS2atx3QT00YeiW+yiURlYCmWfUBkBk32Yk\nqhoQQIrw4g2v+rvjSqDLQ0n5GqSOEKIzTM0JCtlldUBNgA1SR0Eq+Sgvsp4C/oDx\nMZ6i34eQHPH0tftNioxUCZoeL0dsQu4FO3LmxTuSUgXLLk0CAwEAAaNTMFEwHQYD\nVR0OBBYEFFLs/xCOdTXYD7ELFJPBTrBu8HrZMB8GA1UdIwQYMBaAFFLs/xCOdTXY\nD7ELFJPBTrBu8HrZMA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEB\nALTDAtigqSVYpRDVfRj4JJ/USMENfM12tUO/iZv8sM4unkIIvuB+ZmtCBwYvYEav\nOmVhCW+HnCIhWTUJQzq78i/KxkLbWpRYiIvxY6Rk/EelFOXipykthvGf6fjve/kF\nWRyCAx3iQBZuR33K6256xBgWrCmpQ/DqlAeLGQm6VyrgNUUin20lSxjHEGX8vtQ3\n/InhaSoaeWeKmRyvTsamFkk++K4woDY4kkh93iGKKpYWIX8lMJNAsliMlZupfWgU\ns6wvoeWxK9Pc6+gUzkDo0HJB/5ro0n6W1dDCZDX2DNFM9gVn59FBIFfMKlwJkult\n4D2ssSt3V5BqMEpnwumq8Ds=\n-----END CERTIFICATE-----\n"]),
        "RS512": ("eyJhbGciOiJSUzUxMiIsInR5cCI6IkpXVCIsImtpZCI6ImstUlM1MTIifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.aStgk-Rmd8GqAvg1CPAf4H41LZ0T5qzyQxhmd4TQUKU-0BJK8G8ASYwz3Q8iYBrWT3JmfhMjt7xMAeHrNS81wt0mlbojbhcUOcFP93_z1FGjs5wkYQBHpvJV2n6IU1Qnx1lmUoMTM7Ok5TiEWEITM-l89K-lhrgY7W9IH8QDkRu0ICZNR-3DoaxFKA4O82xSZaX8N5R_DoiUxNx7cLZUrrZOe1rGbGZgiiZnqffw-10SSwGQEEz4AHk7FzBg0pzdYspJ3JulxzvWatVperUNqTtXHdMYqYS4EX__cOgVIBavfjLs9ofhG-vKKiQsUS4edBvU64o1Zvi9IIB2jKiQxA", ["-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA6CPtf2WHdzbO0MQctWKK\n7FB7xVlWSik0O1GtODNzJz2GBu/9vKj5cTWFKavvZJgu334HBxFIe3Froxtr0Pm1\nmLS4gWxHOYvJFT19bmyd2r2nRx96RxzEzp9Ygq0uCnNvQ4nYnX0+nGh815jqR+YE\ncEGoLy6u/RJAhi5J9mXyZ5CiWjGToawcapt4uNvm7/IWFj7ZdLZq3HdBPTRh6Jb7\nKJRGVgKZZ9QGQGTfZiSqGhBAivDiDa/6u+NKoMtDSfkapI4QojNMzQkK2WV1QE2A\nDVJHQSr5KC+yngL+gPExnqLfh5Ac8fS1+02KjFQJmh4vR2xC7gU7cubFO5JSBcsu\nTQIDAQAB\n-----END PUBLIC KEY-----\n"]),
        "PS256": ("eyJhbGciOiJQUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6ImstUFMyNTYifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.oK74m-NHQqQj_1o9eOnkNoHi27BsXwVBum18AmyiY4Qrbhf-h0JlctyRMsZ8x0rwqgVpd9KHqFjlNHSGOe1QoNYNNdDOpQuzIvZN1S1LpXzMbiiGeAGteUPT7x-MIgacMlKqa_WzHdGBxEkAPgAisqPx0gNJA4BU14paf0NY1qkm07-OA7HGhPmpLnepev5Ta8qRt2vjj97ZiEZUnukCFyxjm-yK5Wn7iM_PBjFOfeNDS5zxwtzEuWrQfZnLaSU0p6WHMHJdpXYJGF8oyowbhgUF2idpmWVY3onMr4qmA29eCHzCUYI6xBLc39_NH6r30axBUKywP-74dfogi1JKNA", ["-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA6CPtf2WHdzbO0MQctWKK\n7FB7xVlWSik0O1GtODNzJz2GBu/9vKj5cTWFKavvZJgu334HBxFIe3Froxtr0Pm1\nmLS4gWxHOYvJFT19bmyd2r2nRx96RxzEzp9Ygq0uCnNvQ4nYnX0+nGh815jqR+YE\ncEGoLy6u/RJAhi5J9mXyZ5CiWjGToawcapt4uNvm7/IWFj7ZdLZq3HdBPTRh6Jb7\nKJRGVgKZZ9QGQGTfZiSqGhBAivDiDa/6u+NKoMtDSfkapI4QojNMzQkK2WV1QE2A\nDVJHQSr5KC+yngL+gPExnqLfh5Ac8fS1+02KjFQJmh4vR2xC7gU7cubFO5JSBcsu\nTQIDAQAB\n-----END PUBLIC KEY-----\n", "{\"kty\":\"RSA\",\"n\":\"6CPtf2WHdzbO0MQctWKK7FB7xVlWSik0O1GtODNzJz2GBu_9vKj5cTWFKavvZJgu334HBxFIe3Froxtr0Pm1mLS4gWxHOYvJFT19bmyd2r2nRx96RxzEzp9Ygq0uCnNvQ4nYnX0-nGh815jqR-YEcEGoLy6u_RJAhi5J9mXyZ5CiWjGToawcapt4uNvm7_IWFj7ZdLZq3HdBPTRh6Jb7KJRGVgKZZ9QGQGTfZiSqGhBAivDiDa_6u-NKoMtDSfkapI4QojNMzQkK2WV1QE2ADVJHQSr5KC-yngL-gPExnqLfh5Ac8fS1-02KjFQJmh4vR2xC7gU7cubFO5JSBcsuTQ\",\"e\":\"AQAB\",\"kid\":\"k-PS256\"}"]),
        "ES256": ("eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6ImstRVMyNTYifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.ewS0ezrHyX7oGfNTe2kqEQmqs34zZpUEejthe39jNSkxmN91TYqgei_SbhKbYInnhlxN7nTm8xJUlUhzjC69XQ", ["-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAERLKLQnHSOwXoU6UnewbbsxF9nPqj\nQmjWs+90bDgedysy35GtLZwPEbdPvpcrhELDxM6CFFXza0prWZITYQ5KlA==\n-----END PUBLIC KEY-----\n", "{\"kty\":\"EC\",\"x\":\"RLKLQnHSOwXoU6UnewbbsxF9nPqjQmjWs-90bDgedys\",\"y\":\"Mt-RrS2cDxG3T76XK4RCw8TOghRV82tKa1mSE2EOSpQ\",\"crv\":\"P-256\",\"kid\":\"k-ES256\"}"]),
        "ES384": ("eyJhbGciOiJFUzM4NCIsInR5cCI6IkpXVCIsImtpZCI6ImstRVMzODQifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.-cDGMVmsDJpe9_Fz1VUMEJlToe0pohwCBvFsEhHzt_6Hdt__hF8yhH5ZDnjs48OOtWl7FbXRDnyP2jyZ4LwVgvaIh3Wsf8oHvZQO0WM_5xMZoYK7Xh5iRydYOLfEqWSW", ["-----BEGIN PUBLIC KEY-----\nMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE+VwEkTX1LmDiJEF6V0xPyOodl+kMHxZ8\nuhTvfj2UouddodFre3JQYWMEq6wtI+G/OEN7Ht7/MkYMZ1AqHuQ66BQkTbYakFci\nxZonbkH00paV1UNQY4uSRdt+eWHeiM94\n-----END PUBLIC KEY-----\n", "{\"kty\":\"EC\",\"x\":\"-VwEkTX1LmDiJEF6V0xPyOodl-kMHxZ8uhTvfj2UouddodFre3JQYWMEq6wtI-G_\",\"y\":\"OEN7Ht7_MkYMZ1AqHuQ66BQkTbYakFcixZonbkH00paV1UNQY4uSRdt-eWHeiM94\",\"crv\":\"P-384\",\"kid\":\"k-ES384\"}"]),
        "ES512": ("eyJhbGciOiJFUzUxMiIsInR5cCI6IkpXVCIsImtpZCI6ImstRVM1MTIifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.AOFkmZMrY9uMX8gb1ZAvZGwcdWmBrZuo73n_9QeXFe15bhapCkyProZx8zg5jbC0goSk1jbve-jqsshP_AyiKIvEAfWFG_jq1CbOGGgnCQNuKnEgnQWJxqrr1LcRY3rRGUDf-uJi4sHOTvz2XtJanGnLKAyL7S_2fuPkzZnoeqYVuL2v", ["-----BEGIN PUBLIC KEY-----\nMIGbMBAGByqGSM49AgEGBSuBBAAjA4GGAAQAT3lSjIztPF4IY60vPqtcsNYbbLAl\nBiBD+uMsG4JN5OagSDSzky2ArwuxkDwQ4UMdyUWMsLNe10NoFTGwzVx9zGMBNl+U\nIqDxQ/5wGessOk9jrDZpk2/Yx2h6gmOJBbLMET5SsWSGffsvUWFoTMrST1kpnUIG\ndqXhBsia4yvZNcoiNZ0=\n-----END PUBLIC KEY-----\n", "{\"kty\":\"EC\",\"x\":\"AE95UoyM7TxeCGOtLz6rXLDWG2ywJQYgQ_rjLBuCTeTmoEg0s5MtgK8LsZA8EOFDHclFjLCzXtdDaBUxsM1cfcxj\",\"y\":\"ATZflCKg8UP-cBnrLDpPY6w2aZNv2MdoeoJjiQWyzBE-UrFkhn37L1FhaEzK0k9ZKZ1CBnal4QbImuMr2TXKIjWd\",\"crv\":\"P-521\",\"kid\":\"k-ES512\"}"]),
        "EdDSA": ("eyJhbGciOiJFZERTQSIsInR5cCI6IkpXVCIsImtpZCI6ImstRWREU0EifQ.eyJzdWIiOiJleGFtcGxlLXVzZXIiLCJleHAiOjE4OTM0NTYwMDB9.8RBWEm3Kit9Z-MJs1b3wZu3b9AVWlm3FAfuMcEkEZajZnQc2iPvoRLEjI1eIQQPm4M79NoIM19QwSE5rZe8dCw", ["-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEA011YKztDybbK+wRW6573gUHwakz3Wz4tbN3kqF0y0vY=\n-----END PUBLIC KEY-----\n", "{\"crv\":\"Ed25519\",\"x\":\"011YKztDybbK-wRW6573gUHwakz3Wz4tbN3kqF0y0vY\",\"kty\":\"OKP\",\"kid\":\"k-EdDSA\"}"])
    ]

    func testEveryKindOfKeyChecksItsOwnTokenAndNoOther() throws {
        for (algorithm, sample) in Self.samples {
            for key in sample.keys + [sample.keys[0].replacingOccurrences(of: "\n", with: " ")] {
                let reading = try JWTInspector.read(sample.token, key: key)
                guard case .valid(let detail)? = reading.signature, detail.hasPrefix(algorithm) else { XCTFail("\(algorithm) \(String(describing: reading.signature))"); continue }
                XCTAssertTrue(reading.text.hasPrefix("DECODED · SIGNATURE VALID"), reading.text)
            }
            var parts = sample.token.split(separator: ".").map(String.init)
            parts[1] = Data(#"{"sub":"admin","exp":1893456000}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
            let changed = try JWTInspector.read(parts.joined(separator: "."), key: sample.keys[0])
            guard case .mismatch? = changed.signature else { XCTFail(algorithm); continue }
            XCTAssertTrue(changed.text.hasPrefix("DECODED · SIGNATURE DOES NOT MATCH"))
        }
    }

    func testAKeySetIsSearchedByKeyID() throws {
        let set = "{\"keys\":[" + ["ES256", "RS256", "EdDSA"].map { Self.samples[$0]!.keys[1] }.joined(separator: ",") + "]}"
        for algorithm in ["ES256", "RS256", "EdDSA"] {
            guard case .valid? = try JWTInspector.read(Self.samples[algorithm]!.token, key: set).signature else { XCTFail(algorithm); continue }
        }
    }

    func testSharedSecretsAsTextOrBase64() throws {
        let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        XCTAssertEqual(try JWTInspector.read(token, key: "your-256-bit-secret").signature, .valid("HS256"))
        XCTAssertEqual(try JWTInspector.read(token, key: "eW91ci0yNTYtYml0LXNlY3JldA==\n").signature, .valid("HS256 · secret read as Base64"))
        guard case .mismatch? = try JWTInspector.read(token, key: "another").signature else { return XCTFail() }
        XCTAssertNil(try JWTInspector.read(token).signature)
        XCTAssertNil(try JWTInspector.read(token, key: "  ").signature)
    }

    /// The classic attack signs HS256 with the server's public key as the secret; a pasted
    /// public key must never vouch for such a token, and an unsigned one is never valid.
    func testMisleadingTokensAreNotCalledValid() throws {
        func reason(_ token: String, _ key: String) throws -> String? { if case .unusable(let text)? = try JWTInspector.read(token, key: key).signature { return text }; return nil }
        let pem = Self.samples["RS256"]!.keys[0], es = Self.samples["ES256"]!
        XCTAssertTrue(try XCTUnwrap(reason("eyJhbGciOiJIUzI1NiJ9.e30.AAAA", pem)).contains("shared secret"))
        XCTAssertTrue(try XCTUnwrap(reason("eyJhbGciOiJub25lIn0.e30.", pem)).contains("not signed"))
        XCTAssertTrue(try XCTUnwrap(reason(es.token, pem)).contains("elliptic-curve"))
        XCTAssertTrue(try XCTUnwrap(reason(es.token, Self.samples["ES384"]!.keys[0])).contains("another curve"))
        XCTAssertTrue(try XCTUnwrap(reason(es.token, "-----BEGIN " + "PRIVATE KEY-----AAAA-----END PRIVATE KEY-----")).contains("only needs the public key"))
        XCTAssertTrue(try XCTUnwrap(reason(es.token, "secret")).contains("public key"))
    }

    @MainActor
    func testTheKeyIsForgottenWhenTheToolCloses() {
        let model = UtilityWorkbenchModel(command: .jwt, selection: TextSelection(text: Self.samples["ES256"]!.token, anchorRect: nil, appName: "Tests", bundleID: nil, pid: nil), snippets: SnippetStore())
        model.secondInput = "secret"
        model.prepareToKeep()
        XCTAssertEqual(model.secondInput, "")
        XCTAssertFalse(model.input.isEmpty)
    }
}
