// The test kit's corpus entries as test arguments (RBTestKit has no Testing import).

import RBTestKit
import Testing

extension CorpusEntry: CustomTestStringConvertible {
    public var testDescription: String { label }
}
