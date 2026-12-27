import Darwin
import Foundation

signal(SIGPIPE, SIG_IGN)

exit(CLI.run(Array(CommandLine.arguments.dropFirst())))
