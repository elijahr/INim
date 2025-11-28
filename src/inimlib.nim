# MIT License
# Copyright (c) 2024 Elijah Rutschman (fork), 2018-2024 Andrei Regiani (original)
#
# inimlib - Library API for inim (Interactive Nim)
# Designed for embedding in debuggers and other tools.

import std/[os, osproc, strformat, strutils, times, sequtils, json, random, streams]

# Seed RNG once at module load for temp file uniqueness
randomize()

const
  NimblePkgVersion* {.strdefine.} = "0.7.0-lib"

  # Triggers that start an indented block
  IndentTriggers = [
    ",", "=", ":",
    "var", "let", "const", "type", "import",
    "object", "RootObj", "enum"
  ]

  # Preloaded code for every session
  EmbeddedCode* = """
## inim-lib embedded code
{.warning[UnusedImport]: off.}
import typetraits
"""

type
  InimContextError* = object of CatchableError
    ## Raised when injected context fails to compile
    compilerOutput*: string

  EvalErrorKind* = enum
    eekNone = "none"
    eekCompilation = "compilation"
    eekRuntime = "runtime"
    eekTimeout = "timeout"
    eekInternal = "internal"

  EvalResult* = object
    ## Result of evaluating an expression
    success*: bool
    output*: string           ## The output/result of the expression
    nimType*: string          ## Detected Nim type (if applicable)
    error*: string            ## Error message (if failed)
    errorKind*: EvalErrorKind ## Category of error
    rawCompilerOutput*: string ## Full compiler output for debugging

  InimSessionConfig* = object
    ## Configuration for an inim session
    nimBinary*: string        ## Path to nim compiler (default: "nim")
    flags*: string            ## Additional compiler flags
    showTypes*: bool          ## Include type info in output
    timeoutMs*: int           ## Evaluation timeout in milliseconds (0 = no timeout)

  InimSession* = ref object
    ## An interactive Nim evaluation session
    config: InimSessionConfig

    # Session state
    validCode: string         ## All statements that compiled successfully
    tempIndentCode: string    ## Pending code for indented blocks
    indentLevel: int          ## Current indentation level
    previouslyIndented: bool
    currentOutputLine: int    ## Track output lines for incremental display

    # File handles
    bufferSource: string      ## Path to temp .nim file
    buffer: File              ## File handle for writing

    # Context injection
    injectedContext: string   ## Variable declarations from debugger

proc newDefaultConfig*(): InimSessionConfig =
  ## Create default session configuration
  InimSessionConfig(
    nimBinary: "nim",
    flags: "",
    showTypes: true,
    timeoutMs: 5000  # 5 second default timeout
  )

proc generateTempPath(): string =
  ## Generate a unique temporary file path
  let uniquePrefix = epochTime().int
  let randomSuffix = rand(int.high)
  getTempDir() / fmt"inimlib_{uniquePrefix}_{randomSuffix}.nim"

proc compileCode(session: InimSession): tuple[output: string, exitCode: int, timedOut: bool] =
  ## Compile and run the buffer file
  ## Returns (output, exitCode, timedOut)
  var args = @[
    "compile",
    "--run",
    "--verbosity=0",
    "--hints=off",
    "--path=./",
    "--passL:-w"
  ]

  # Add custom flags if provided
  if session.config.flags.len > 0:
    for flag in session.config.flags.splitWhitespace():
      if flag.len > 0:
        args.add(flag)

  args.add(session.bufferSource)

  let process = startProcess(
    session.config.nimBinary,
    args = args,
    options = {poUsePath, poStdErrToStdOut}
  )
  defer: process.close()

  # Use polling loop for reliable cross-platform timeout
  let startTime = epochTime()
  let timeoutSec = if session.config.timeoutMs > 0: session.config.timeoutMs.float / 1000.0 else: -1.0
  const pollIntervalMs = 50  # Check every 50ms

  while true:
    # Check if process finished
    if not process.running():
      result.exitCode = process.peekExitCode()
      result.output = process.outputStream.readAll()
      return

    # Check for timeout
    if timeoutSec > 0 and (epochTime() - startTime) > timeoutSec:
      process.kill()
      discard process.waitForExit()  # Reap the process
      result.timedOut = true
      result.exitCode = -1
      result.output = "Evaluation timed out after " & $session.config.timeoutMs & "ms"
      return

    sleep(pollIntervalMs)

proc bufferRestoreValidCode(session: InimSession) =
  ## Reset buffer to last known good state
  if session.buffer != nil:
    session.buffer.close()

  session.buffer = open(session.bufferSource, fmWrite)
  session.buffer.writeLine(EmbeddedCode)

  # Write injected context first (debugger variables)
  if session.injectedContext.len > 0:
    session.buffer.writeLine(session.injectedContext)

  session.buffer.write(session.validCode)
  session.buffer.flushFile()

proc hasIndentTrigger(line: string): bool =
  ## Check if line ends with an indent trigger
  if line.len == 0:
    return false
  let stripped = line.strip()
  for trigger in IndentTriggers:
    if stripped.endsWith(trigger):
      return true
  return false

proc parseCompilerError(output: string): tuple[message: string, isTypeError: bool] =
  ## Parse compiler output to extract error message
  # Format: "filename.nim(line, col) Error: message"
  let pos = output.find(")") + 2
  if pos > 1 and pos < output.len:
    result.message = output[pos..^1].strip()
  else:
    result.message = output.strip()

  result.isTypeError = output.contains("has to be used") or
                       output.contains("has to be discarded")

proc extractTypeFromError(errorMsg: string): string =
  ## Extract type name from "expression has to be used" error
  # Message format: "expression 'X' is of type 'T' and has to be used"
  # Find " is of type '" and extract type until the next "'"
  let typeStart = errorMsg.find(" is of type '")
  if typeStart < 0:
    return ""

  let typeBegin = typeStart + " is of type '".len
  let typeEnd = errorMsg.find("'", typeBegin)
  if typeEnd < 0:
    return ""

  return errorMsg[typeBegin ..< typeEnd]

proc newInimSession*(config: InimSessionConfig = newDefaultConfig()): InimSession =
  ## Create a new inim session
  result = InimSession(
    config: config,
    validCode: "",
    tempIndentCode: "",
    indentLevel: 0,
    previouslyIndented: false,
    currentOutputLine: 0,
    bufferSource: generateTempPath(),
    injectedContext: ""
  )

  # Initialize buffer with embedded code
  result.bufferRestoreValidCode()

  # Do a dummy compilation to warm up the cache
  discard result.compileCode()

proc destroy*(session: InimSession) =
  ## Clean up session resources
  if session.buffer != nil:
    session.buffer.close()

  # Remove temp files
  if fileExists(session.bufferSource):
    removeFile(session.bufferSource)

  # Remove compiled binary (same name without .nim extension)
  if session.bufferSource.len >= 5 and session.bufferSource.endsWith(".nim"):
    let binaryPath = session.bufferSource[0..^5]
    if fileExists(binaryPath):
      removeFile(binaryPath)

proc injectContext*(session: InimSession, declarations: string) =
  ## Inject variable declarations into the session
  ## These will be available for all subsequent evaluations
  ##
  ## Raises InimContextError if the context fails to compile.
  ##
  ## Example:
  ##   session.injectContext("""
  ##     let x: int = 42
  ##     let name: string = "Alice"
  ##   """)
  session.injectedContext = declarations
  session.bufferRestoreValidCode()

  # Recompile to validate context
  let (compileOutput, exitCode, _) = session.compileCode()
  if exitCode != 0:
    # Context didn't compile - restore without it and raise
    session.injectedContext = ""
    session.bufferRestoreValidCode()
    var err = newException(InimContextError, "Injected context failed to compile")
    err.compilerOutput = compileOutput
    raise err

proc clearContext*(session: InimSession) =
  ## Clear any injected context
  session.injectedContext = ""
  session.bufferRestoreValidCode()

proc reset*(session: InimSession) =
  ## Reset session to initial state (clears all code and context)
  session.validCode = ""
  session.tempIndentCode = ""
  session.indentLevel = 0
  session.previouslyIndented = false
  session.currentOutputLine = 0
  session.injectedContext = ""
  session.bufferRestoreValidCode()

proc evaluate*(session: InimSession, expression: string): EvalResult =
  ## Evaluate a Nim expression and return the result
  ##
  ## Handles:
  ## - Statements (let, var, type, proc, etc.)
  ## - Expressions (returns their value and type)
  ## - Multi-line blocks (tracks indentation)
  ##
  ## Example:
  ##   let result = session.evaluate("1 + 2")
  ##   assert result.success
  ##   assert result.output == "3"
  ##   assert result.nimType == "int"

  result = EvalResult(
    success: false,
    errorKind: eekNone
  )

  let currentExpression = expression.strip()

  # Handle empty input - closes indent blocks
  if currentExpression.len == 0:
    if session.indentLevel > 0:
      session.indentLevel -= 1
      # If we just closed the block (indent level now 0), fall through to compile
      if session.indentLevel == 0 and session.tempIndentCode.len > 0:
        discard  # Continue to compile the accumulated code
      else:
        result.success = true
        return
    else:
      result.success = true
      return

  # Handle else/elif (decrease indent before adding)
  if currentExpression.startsWith("else") or currentExpression.startsWith("elif"):
    if session.indentLevel > 0:
      session.indentLevel -= 1

  # Write to buffer with current indentation
  let indentedLine = "  ".repeat(session.indentLevel) & currentExpression
  session.buffer.writeLine(indentedLine)
  session.buffer.flushFile()

  # Check for indent trigger
  if currentExpression.hasIndentTrigger():
    if not session.previouslyIndented:
      session.indentLevel += 1
      session.previouslyIndented = true

  # If still in indent, accumulate code and wait
  if session.indentLevel > 0:
    # Preserve indentation in tempIndentCode
    session.tempIndentCode &= indentedLine & "\n"
    result.success = true
    result.output = ""  # Indicate we're waiting for more input
    return

  # Compile the buffer
  let (output, exitCode, timedOut) = session.compileCode()

  # Handle timeout
  if timedOut:
    session.bufferRestoreValidCode()
    result.error = output
    result.errorKind = eekTimeout
    session.tempIndentCode = ""
    session.previouslyIndented = false
    return
  result.rawCompilerOutput = output

  if exitCode == 0:
    # Success - update valid code
    if session.tempIndentCode.len > 0:
      session.validCode &= session.tempIndentCode
    else:
      session.validCode &= currentExpression & "\n"

    # Extract new output (lines we haven't seen)
    let lines = output.splitLines()
    let newLines = lines[session.currentOutputLine..^1]
    result.output = newLines.filterIt(it.len > 0).join("\n")
    result.success = true
    session.currentOutputLine = lines.len - 1

    # Roll back echoes (don't persist in validCode)
    # Use precise matching to avoid false positives like "echoServer"
    let stripped = currentExpression.strip()
    if stripped.startsWith("echo ") or stripped.startsWith("echo(") or
       stripped == "echo" or "\necho " in currentExpression:
      session.bufferRestoreValidCode()

  else:
    # Check if this is a "value not used" error (expression without echo)
    let (errorMsg, isTypeError) = parseCompilerError(output)

    if isTypeError and session.indentLevel == 0:
      # Try wrapping in echo to get the value
      session.bufferRestoreValidCode()

      let echoExpr = if session.config.showTypes:
        fmt"""echo $({currentExpression}) & " : " & $(type({currentExpression}))"""
      else:
        fmt"""echo $({currentExpression})"""

      session.buffer.writeLine(echoExpr)
      session.buffer.flushFile()

      let (echoOutput, echoExitCode, echoTimedOut) = session.compileCode()

      if echoTimedOut:
        session.bufferRestoreValidCode()
        result.error = echoOutput
        result.errorKind = eekTimeout
        session.tempIndentCode = ""
        session.previouslyIndented = false
        return

      if echoExitCode == 0:
        # Extract type from original error
        result.nimType = extractTypeFromError(errorMsg)

        # Get the output
        let lines = echoOutput.splitLines()
        let newLines = lines[session.currentOutputLine..^1]
        let rawOutput = newLines.filterIt(it.len > 0).join("\n")

        # Parse output to separate value from type (if showTypes)
        if session.config.showTypes and " : " in rawOutput:
          let parts = rawOutput.rsplit(" : ", maxsplit=1)
          result.output = parts[0]
          if result.nimType.len == 0 and parts.len > 1:
            result.nimType = parts[1]
        else:
          result.output = rawOutput

        result.success = true

        # Roll back - don't persist the echo wrapper
        session.bufferRestoreValidCode()
      else:
        # Echo also failed - report original error
        session.bufferRestoreValidCode()
        result.error = errorMsg
        result.errorKind = eekCompilation
        session.indentLevel = 0
    else:
      # Regular compilation error
      session.bufferRestoreValidCode()

      if output.contains("Error: unhandled exception:"):
        # Runtime error
        result.errorKind = eekRuntime
        let lines = output.splitLines().filterIt(not it.isEmptyOrWhitespace)
        if lines.len >= 3:
          result.error = lines[^3]
        else:
          result.error = output
      else:
        # Compilation error
        result.errorKind = eekCompilation
        result.error = errorMsg

      session.indentLevel = 0

  # Clean up
  session.tempIndentCode = ""
  session.previouslyIndented = false

proc evaluateMultiline*(session: InimSession, code: string): EvalResult =
  ## Evaluate multiple lines of code at once
  ## Returns result of the final expression/statement
  let lines = code.strip().splitLines()
  for line in lines:
    result = session.evaluate(line)
    if not result.success and result.errorKind != eekNone:
      return  # Stop on first real error

  # If we're still in an indent block, close it with empty line
  while session.indentLevel > 0:
    result = session.evaluate("")
    if not result.success and result.errorKind != eekNone:
      return

proc toJson*(evalResult: EvalResult): JsonNode =
  ## Convert EvalResult to JSON for IPC
  %*{
    "success": evalResult.success,
    "output": evalResult.output,
    "nimType": evalResult.nimType,
    "error": evalResult.error,
    "errorKind": $evalResult.errorKind,
    "rawCompilerOutput": evalResult.rawCompilerOutput
  }

proc `$`*(evalResult: EvalResult): string =
  ## String representation of EvalResult
  if evalResult.success:
    if evalResult.nimType.len > 0:
      fmt"{evalResult.output} : {evalResult.nimType}"
    else:
      evalResult.output
  else:
    fmt"Error ({evalResult.errorKind}): {evalResult.error}"

when isMainModule:
  proc main() =
    echo "Testing inimlib..."

    let session = newInimSession()
    defer: session.destroy()

    # Test simple expression
    var r = session.evaluate("1 + 2")
    echo "1 + 2 = ", r
    assert r.success, "Expected success for '1 + 2', got: " & $r
    assert r.output == "3", "Expected output '3', got: '" & r.output & "'"

    # Test variable declaration
    r = session.evaluate("let x = 42")
    echo "let x = 42: ", r
    assert r.success

    # Test using variable
    r = session.evaluate("x * 2")
    echo "x * 2 = ", r
    assert r.success
    assert r.output == "84", "Expected output '84', got: '" & r.output & "'"

    # Test string expression
    r = session.evaluate(""""hello".len""")
    echo "\"hello\".len = ", r
    assert r.success

    # Test context injection
    session.injectContext("""
let debugVar: int = 100
let debugName: string = "test"
""")

    r = session.evaluate("debugVar + x")
    echo "debugVar + x = ", r
    assert r.success
    assert r.output == "142", "Expected output '142', got: '" & r.output & "'"

    r = session.evaluate("debugName")
    echo "debugName = ", r
    assert r.success

    # Test error
    r = session.evaluate("undefinedVar")
    echo "undefinedVar: ", r
    assert not r.success
    assert r.errorKind == eekCompilation

    # Test bad context injection raises exception
    var caughtException = false
    try:
      session.injectContext("let badSyntax = ")  # Invalid Nim
    except InimContextError as e:
      caughtException = true
      echo "Caught expected InimContextError: ", e.msg
      assert e.compilerOutput.len > 0, "Expected compiler output in exception"
    assert caughtException, "Expected InimContextError for bad context"

    # Test multiline
    r = session.evaluateMultiline("""
proc add(a, b: int): int =
  a + b
""")
    assert r.success

    r = session.evaluate("add(10, 20)")
    echo "add(10, 20) = ", r
    assert r.success
    assert r.output == "30", "Expected '30' but got '" & r.output & "'"
    assert r.nimType == "int", "Expected type 'int' but got '" & r.nimType & "'"

    # Test timeout functionality
    echo "Testing timeout..."
    var shortConfig = newDefaultConfig()
    shortConfig.timeoutMs = 1000  # 1 second timeout
    let timeoutSession = newInimSession(shortConfig)
    defer: timeoutSession.destroy()

    r = timeoutSession.evaluateMultiline("""
while true:
  discard
""")
    echo "Timeout test: ", r
    assert not r.success, "Expected failure for infinite loop"
    assert r.errorKind == eekTimeout, "Expected timeout error, got: " & $r.errorKind

    echo "All tests passed!"

  main()
