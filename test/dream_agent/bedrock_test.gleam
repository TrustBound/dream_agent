//// Four independent AWS Smithy SignatureV4 5.3.5 fixtures. All keys are
//// synthetic and no AWS credential provider or network is involved.

import dream_agent/bedrock.{
  type Credentials, type Request, type RequestRecord, Converse, ConverseStream,
  InvokeModel, InvokeModelStream, Request, RequestRecord, create_credentials,
  run_signed_request, set_session_token,
}
import dream_agent/failure.{
  type ProviderFailure, CredentialsRejected, InvalidBedrockHost, InvalidModelId,
  InvalidRequest, InvalidSigningRegion, Overloaded, PartialByte,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/option.{type Option, None, Some}
import gleam/time/timestamp.{type Timestamp, parse_rfc3339}
import snippets/sign_request.{sign_request}

type Wire =
  #(RequestRecord, List(#(String, String)), BitArray)

pub fn tests() -> TestSuite {
  describe("Bedrock request signing", [
    it("match the Smithy InvokeModel signature, target and bytes", fn() {
      // Arrange
      let request =
        Request(
          "bedrock-runtime.us-east-1.amazonaws.com",
          "us-east-1",
          "anthropic.claude-v2:1",
          InvokeModel,
          from_string("{\"text\":\"hi\"}"),
        )

      // Act
      let actual = run_fixture(request, Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          RequestRecord(
            "POST",
            "bedrock-runtime.us-east-1.amazonaws.com",
            "/model/anthropic.claude-v2%3A1/invoke",
            "us-east-1",
            "e7b995efa755c5ff3b84d2188b58cb4ae916a59470eb3761df8a814f11763500",
          ),
          [
            #(
              "authorization",
              "AWS4-HMAC-SHA256 Credential=EXAMPLEACCESS/20250203/us-east-1/bedrock/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=96a1322b052c3a58c2a91ba738b0fb9baa85c4ebc94d069105c0c87dc9efe98e",
            ),
            #("content-type", "application/json"),
            #("host", "bedrock-runtime.us-east-1.amazonaws.com"),
            #(
              "x-amz-content-sha256",
              "e7b995efa755c5ff3b84d2188b58cb4ae916a59470eb3761df8a814f11763500",
            ),
            #("x-amz-date", "20250203T040506Z"),
          ],
          from_string("{\"text\":\"hi\"}"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to match the Smithy InvokeModel signature, target and bytes",
      )
    }),
    it("match the Smithy InvokeModelStream signature, target and bytes", fn() {
      // Arrange
      let request =
        Request(
          "bedrock-runtime.eu-west-1.amazonaws.com",
          "eu-west-1",
          "arn:aws:bedrock:eu-west-1:123456789012:inference-profile/test:1",
          InvokeModelStream,
          from_string("{\"text\":\"こんにちは\"}"),
        )

      // Act
      let actual =
        sign_request(
          request,
          at(),
          "EXAMPLEACCESS",
          "example-secret-never-real",
          "session/Example+token=",
          capture,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          RequestRecord(
            "POST",
            "bedrock-runtime.eu-west-1.amazonaws.com",
            "/model/arn%3Aaws%3Abedrock%3Aeu-west-1%3A123456789012%3Ainference-profile%2Ftest%3A1/invoke-with-response-stream",
            "eu-west-1",
            "554050dde259aaf8dc56bd8874d9e65a2905f81f1d51874090824f62668885a0",
          ),
          [
            #(
              "authorization",
              "AWS4-HMAC-SHA256 Credential=EXAMPLEACCESS/20250203/eu-west-1/bedrock/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date;x-amz-security-token, Signature=48625d89519bd674b1ae7b610a0977db731ce404d2627eb728ac12f8d1c8f1f1",
            ),
            #("content-type", "application/json"),
            #("host", "bedrock-runtime.eu-west-1.amazonaws.com"),
            #(
              "x-amz-content-sha256",
              "554050dde259aaf8dc56bd8874d9e65a2905f81f1d51874090824f62668885a0",
            ),
            #("x-amz-date", "20250203T040506Z"),
            #("x-amz-security-token", "session/Example+token="),
          ],
          from_string("{\"text\":\"こんにちは\"}"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to match the Smithy InvokeModelStream signature, target and bytes",
      )
    }),
    it("return only request metadata to a recorder", fn() {
      // Arrange
      let request =
        Request(
          "bedrock-runtime.eu-west-1.amazonaws.com",
          "eu-west-1",
          "arn:aws:bedrock:eu-west-1:123456789012:inference-profile/test:1",
          InvokeModelStream,
          from_string("{\"text\":\"こんにちは\"}"),
        )

      // Act
      let actual =
        sign_request(
          request,
          at(),
          "EXAMPLEACCESS",
          "example-secret-never-real",
          "session/Example+token=",
          fn(record, _headers, _bytes) { Ok(record) },
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(RequestRecord(
          "POST",
          "bedrock-runtime.eu-west-1.amazonaws.com",
          "/model/arn%3Aaws%3Abedrock%3Aeu-west-1%3A123456789012%3Ainference-profile%2Ftest%3A1/invoke-with-response-stream",
          "eu-west-1",
          "554050dde259aaf8dc56bd8874d9e65a2905f81f1d51874090824f62668885a0",
        )),
      )
      |> or_fail_with(
        "Expected the operation to return only request metadata to a recorder",
      )
    }),
    it("match the Smithy Converse signature, target and bytes", fn() {
      // Arrange
      let request =
        Request(
          "bedrock-runtime.us-west-2.amazonaws.com",
          "us-west-2",
          "test.id",
          Converse,
          from_string("{}"),
        )

      // Act
      let actual = run_fixture(request, Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          RequestRecord(
            "POST",
            "bedrock-runtime.us-west-2.amazonaws.com",
            "/model/test.id/converse",
            "us-west-2",
            "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a",
          ),
          [
            #(
              "authorization",
              "AWS4-HMAC-SHA256 Credential=EXAMPLEACCESS/20250203/us-west-2/bedrock/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=6de1a9ef5335deffe00bd84d32496fb727a7791a71bf92d8f24e6553b2fa85ac",
            ),
            #("content-type", "application/json"),
            #("host", "bedrock-runtime.us-west-2.amazonaws.com"),
            #(
              "x-amz-content-sha256",
              "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a",
            ),
            #("x-amz-date", "20250203T040506Z"),
          ],
          from_string("{}"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to match the Smithy Converse signature, target and bytes",
      )
    }),
    it("match the Smithy ConverseStream signature, target and bytes", fn() {
      // Arrange
      let request =
        Request(
          "bedrock-runtime.us-west-2.amazonaws.com",
          "us-west-2",
          "test.id",
          ConverseStream,
          from_string("{}"),
        )

      // Act
      let actual = run_fixture(request, Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          RequestRecord(
            "POST",
            "bedrock-runtime.us-west-2.amazonaws.com",
            "/model/test.id/converse-stream",
            "us-west-2",
            "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a",
          ),
          [
            #(
              "authorization",
              "AWS4-HMAC-SHA256 Credential=EXAMPLEACCESS/20250203/us-west-2/bedrock/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=1aaacc9103e509e887532d4aaf92165b97bd48ac3567987645652b2efd51eb65",
            ),
            #("content-type", "application/json"),
            #("host", "bedrock-runtime.us-west-2.amazonaws.com"),
            #(
              "x-amz-content-sha256",
              "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a",
            ),
            #("x-amz-date", "20250203T040506Z"),
          ],
          from_string("{}"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to match the Smithy ConverseStream signature, target and bytes",
      )
    }),
    it("refuse a missing role identity", fn() {
      // Act
      let actual = run_fixture(request(), None)

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with(
        "Expected the operation to refuse a missing role identity",
      )
    }),
    it("refuse an empty access key", fn() {
      // Act
      let actual =
        run_fixture(request(), Some(create_credentials("", "secret")))

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with("Expected the operation to refuse an empty access key")
    }),
    it("refuse an empty secret", fn() {
      // Act
      let actual =
        run_fixture(request(), Some(create_credentials("access", "")))

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with("Expected the operation to refuse an empty secret")
    }),
    it("reject header injection in an access key", fn() {
      // Act
      let actual =
        run_fixture(
          request(),
          Some(create_credentials("key\r\nother: value", "secret")),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with(
        "Expected the operation to reject header injection in an access key",
      )
    }),
    it("reject header injection in a session token", fn() {
      // Act
      let actual =
        run_fixture(
          request(),
          Some(set_session_token(identity(), "token\nextra")),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with(
        "Expected the operation to reject header injection in a session token",
      )
    }),
    it("reject an empty session token", fn() {
      // Act
      let actual =
        run_fixture(request(), Some(set_session_token(identity(), "")))

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with("Expected the operation to reject an empty session token")
    }),
    it("refuse a host carrying a path", fn() {
      // Act
      let actual =
        run_fixture(
          Request(..request(), host: "example.org/foreign"),
          Some(identity()),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with("Expected the operation to refuse a host carrying a path")
    }),
    it("reject credentials in a host authority", fn() {
      // Act
      let actual =
        run_fixture(
          Request(..request(), host: "key@example.org"),
          Some(identity()),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with(
        "Expected the operation to reject credentials in a host authority",
      )
    }),
    it("refuse a query embedded in the host", fn() {
      // Act
      let actual =
        run_fixture(
          Request(..request(), host: "example.org?value"),
          Some(identity()),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with(
        "Expected the operation to refuse a query embedded in the host",
      )
    }),
    it("refuse an absent host", fn() {
      // Act
      let actual = run_fixture(Request(..request(), host: ""), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with("Expected the operation to refuse an absent host")
    }),
    it("refuse a space in an endpoint", fn() {
      // Act
      let actual =
        run_fixture(
          Request(..request(), host: "example .org"),
          Some(identity()),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with("Expected the operation to refuse a space in an endpoint")
    }),
    it("refuse a header delimiter in an endpoint", fn() {
      // Act
      let actual =
        run_fixture(
          Request(..request(), host: "example.org\r\nother"),
          Some(identity()),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidBedrockHost)))
      |> or_fail_with(
        "Expected the operation to refuse a header delimiter in an endpoint",
      )
    }),
    it("reject a path separator in a region", fn() {
      // Act
      let actual =
        run_fixture(Request(..request(), region: "us/west"), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidSigningRegion)))
      |> or_fail_with(
        "Expected the operation to reject a path separator in a region",
      )
    }),
    it("reject an empty region", fn() {
      // Act
      let actual =
        run_fixture(Request(..request(), region: ""), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidSigningRegion)))
      |> or_fail_with("Expected the operation to reject an empty region")
    }),
    it("reject an empty model identifier", fn() {
      // Act
      let actual =
        run_fixture(Request(..request(), model_id: ""), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidModelId)))
      |> or_fail_with(
        "Expected the operation to reject an empty model identifier",
      )
    }),
    it("reject a relative model path", fn() {
      // Act
      let actual =
        run_fixture(Request(..request(), model_id: ".."), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidModelId)))
      |> or_fail_with("Expected the operation to reject a relative model path")
    }),
    it("refuse a partial body byte before signing", fn() {
      // Act
      let actual =
        run_fixture(Request(..request(), body: <<1:1>>), Some(identity()))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(PartialByte)))
      |> or_fail_with(
        "Expected the operation to refuse a partial body byte before signing",
      )
    }),
    it("preserve a typed transport failure", fn() {
      // Act
      let actual =
        run_signed_request(
          request(),
          at: at(),
          credentials: fn() { Some(identity()) },
          send: fn(_, _, _) { Error(Overloaded) },
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(Overloaded))
      |> or_fail_with(
        "Expected the operation to preserve a typed transport failure",
      )
    }),
  ])
}

fn at() -> Timestamp {
  let assert Ok(time) = parse_rfc3339("2025-02-03T04:05:06.567Z")
  time
}

fn request() -> Request {
  Request(
    "bedrock-runtime.us-east-1.amazonaws.com",
    "us-east-1",
    "anthropic.claude-v2:1",
    InvokeModel,
    from_string("{\"text\":\"hi\"}"),
  )
}

fn identity() -> Credentials {
  create_credentials(
    access_key_id: "EXAMPLEACCESS",
    secret_access_key: "example-secret-never-real",
  )
}

fn capture(
  record: RequestRecord,
  headers: List(#(String, String)),
  body: BitArray,
) -> Result(Wire, ProviderFailure) {
  Ok(#(record, headers, body))
}

fn run_fixture(
  request: Request,
  credentials: Option(Credentials),
) -> Result(Wire, ProviderFailure) {
  run_signed_request(
    request,
    at: at(),
    credentials: fn() { credentials },
    send: capture,
  )
}
