import Foundation
import SSHKit

exit(AskPassHelper.run(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment))
