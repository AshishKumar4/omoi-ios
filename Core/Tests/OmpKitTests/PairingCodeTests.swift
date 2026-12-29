import Testing

@testable import OmpKit

@Test func readsOnlyAPairingCode() {
	let code = PairingCode("omp-remote://pair?host=100.64.0.1&port=47821&fp=abc-_&secret=s3cret")
	#expect(code?.host == "100.64.0.1")
	#expect(code?.port == 47821)
	#expect(code?.fingerprint == "abc-_")
	#expect(PairingCode("https://example.com/pair?host=a&port=1&fp=b&secret=c") == nil)
	#expect(PairingCode("omp-remote://pair?host=a&port=99999&fp=b&secret=c") == nil)
}
