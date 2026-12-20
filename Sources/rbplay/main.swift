// rbplay, the Mac command-line player; the work is in Rbplay.swift.

#if os(macOS)
import Foundation

exit(run(Array(CommandLine.arguments.dropFirst())))
#endif
