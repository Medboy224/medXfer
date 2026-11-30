package pake

import "crypto/sha512"

// The draft's functions that only its test vectors use (#156): medXfer runs CPace in the
// initiator-responder setting, whose transcript Finish builds itself, and needs no sid_output.

const sidOutputLabel = "CPaceSidOutput"

// lexLarger reports whether a > b in lexicographical order (draft A.3.1).
func lexLarger(a, b []byte) bool {
	for i := 0; i < min(len(a), len(b)); i++ {
		if a[i] != b[i] {
			return a[i] > b[i]
		}
	}
	return len(a) > len(b)
}

// oCat is the ordered concatenation (draft A.3.2).
func oCat(a, b []byte) []byte {
	if lexLarger(a, b) {
		return append(append([]byte("oc"), a...), b...)
	}
	return append(append([]byte("oc"), b...), a...)
}

// transcriptIR is the transcript of the initiator-responder setting (draft A.3.4), as Finish
// builds it: A's message first.
func transcriptIR(ya, ada, yb, adb []byte) []byte {
	return append(lvCat(ya, ada), lvCat(yb, adb)...)
}

// transcriptOC is the transcript without roles (draft A.3.6).
func transcriptOC(ya, ada, yb, adb []byte) []byte {
	return oCat(lvCat(ya, ada), lvCat(yb, adb))
}

// sidOutput is the public session identifier of draft §10.6.
func sidOutput(transcript []byte) []byte {
	h := sha512.Sum512(append([]byte(sidOutputLabel), transcript...))
	return h[:]
}
