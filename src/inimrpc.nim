# MIT License
# Copyright (c) 2024 Elijah Rutschman (fork), 2018-2024 Andrei Regiani (original)
#
# inimrpc - JSON-RPC server for inim-lib
# Enables TypeScript/external tools to communicate with inim sessions.
#
# Protocol: JSON-RPC 2.0 over stdin/stdout (line-delimited)
#
# Methods:
#   initialize(config?)    - Create session, return session info
#   evaluate(expression)   - Evaluate single expression
#   evaluateMultiline(code) - Evaluate multiline code
#   injectContext(declarations) - Set debugger variable context
#   clearContext()         - Clear injected context
#   reset()                - Reset session to initial state
#   shutdown()             - Clean up and exit

import std/json
import inimlib

const
  Version* = "0.1.0"

  # JSON-RPC 2.0 error codes
  ParseError = -32700
  InvalidRequest = -32600
  MethodNotFound = -32601
  InvalidParams = -32602
  InternalError = -32603

type
  JsonRpcError = object
    code: int
    message: string
    data: JsonNode

var
  session: InimSession = nil
  running = true

proc makeErrorResponse(id: JsonNode, error: JsonRpcError): JsonNode =
  result = %*{
    "jsonrpc": "2.0",
    "error": {
      "code": error.code,
      "message": error.message
    },
    "id": id
  }
  if error.data != nil:
    result["error"]["data"] = error.data

proc makeSuccessResponse(id: JsonNode, resultData: JsonNode): JsonNode =
  %*{
    "jsonrpc": "2.0",
    "result": resultData,
    "id": id
  }

proc handleInitialize(params: JsonNode): JsonNode =
  ## Initialize a new session with optional configuration
  if session != nil:
    session.destroy()

  var config = newDefaultConfig()

  if params != nil and params.kind == JObject:
    if params.hasKey("nimBinary"):
      config.nimBinary = params["nimBinary"].getStr()
    if params.hasKey("flags"):
      config.flags = params["flags"].getStr()
    if params.hasKey("showTypes"):
      config.showTypes = params["showTypes"].getBool()
    if params.hasKey("timeoutMs"):
      config.timeoutMs = params["timeoutMs"].getInt()

  session = newInimSession(config)

  %*{
    "initialized": true,
    "version": Version,
    "config": {
      "nimBinary": config.nimBinary,
      "flags": config.flags,
      "showTypes": config.showTypes,
      "timeoutMs": config.timeoutMs
    }
  }

proc handleEvaluate(params: JsonNode): JsonNode =
  ## Evaluate a single expression
  if session == nil:
    raise newException(ValueError, "Session not initialized. Call 'initialize' first.")

  if params == nil or not params.hasKey("expression"):
    raise newException(ValueError, "Missing required parameter: expression")

  let expression = params["expression"].getStr()
  let evalResult = session.evaluate(expression)
  evalResult.toJson()

proc handleEvaluateMultiline(params: JsonNode): JsonNode =
  ## Evaluate multiple lines of code
  if session == nil:
    raise newException(ValueError, "Session not initialized. Call 'initialize' first.")

  if params == nil or not params.hasKey("code"):
    raise newException(ValueError, "Missing required parameter: code")

  let code = params["code"].getStr()
  let evalResult = session.evaluateMultiline(code)
  evalResult.toJson()

proc handleInjectContext(params: JsonNode): JsonNode =
  ## Inject variable declarations into the session
  if session == nil:
    raise newException(ValueError, "Session not initialized. Call 'initialize' first.")

  if params == nil or not params.hasKey("declarations"):
    raise newException(ValueError, "Missing required parameter: declarations")

  let declarations = params["declarations"].getStr()
  session.injectContext(declarations)

  %*{"success": true}

proc handleClearContext(params: JsonNode): JsonNode =
  ## Clear injected context
  if session == nil:
    raise newException(ValueError, "Session not initialized. Call 'initialize' first.")

  session.clearContext()
  %*{"success": true}

proc handleReset(params: JsonNode): JsonNode =
  ## Reset session to initial state
  if session == nil:
    raise newException(ValueError, "Session not initialized. Call 'initialize' first.")

  session.reset()
  %*{"success": true}

proc handleShutdown(params: JsonNode): JsonNode =
  ## Shut down the server
  if session != nil:
    session.destroy()
    session = nil

  running = false
  %*{"success": true}

proc dispatch(methodName: string, params: JsonNode): JsonNode =
  ## Dispatch to the appropriate handler
  case methodName
  of "initialize":
    handleInitialize(params)
  of "evaluate":
    handleEvaluate(params)
  of "evaluateMultiline":
    handleEvaluateMultiline(params)
  of "injectContext":
    handleInjectContext(params)
  of "clearContext":
    handleClearContext(params)
  of "reset":
    handleReset(params)
  of "shutdown":
    handleShutdown(params)
  else:
    raise newException(KeyError, "Unknown method: " & methodName)

proc processRequest(line: string): string =
  ## Process a single JSON-RPC request and return the response
  var request: JsonNode
  var id: JsonNode = newJNull()

  # Parse JSON
  try:
    request = parseJson(line)
  except JsonParsingError:
    let error = JsonRpcError(
      code: ParseError,
      message: "Parse error: Invalid JSON"
    )
    return $makeErrorResponse(id, error)

  # Validate JSON-RPC structure
  if request.kind != JObject:
    let error = JsonRpcError(
      code: InvalidRequest,
      message: "Invalid Request: Expected object"
    )
    return $makeErrorResponse(id, error)

  # Extract id (can be null for notifications, but we always respond)
  if request.hasKey("id"):
    id = request["id"]

  # Check jsonrpc version
  if not request.hasKey("jsonrpc") or request["jsonrpc"].getStr() != "2.0":
    let error = JsonRpcError(
      code: InvalidRequest,
      message: "Invalid Request: Missing or invalid 'jsonrpc' field"
    )
    return $makeErrorResponse(id, error)

  # Check method
  if not request.hasKey("method") or request["method"].kind != JString:
    let error = JsonRpcError(
      code: InvalidRequest,
      message: "Invalid Request: Missing or invalid 'method' field"
    )
    return $makeErrorResponse(id, error)

  let methodName = request["method"].getStr()
  let params = if request.hasKey("params"): request["params"] else: nil

  # Dispatch and handle errors
  try:
    let resultData = dispatch(methodName, params)
    return $makeSuccessResponse(id, resultData)
  except KeyError as e:
    let error = JsonRpcError(
      code: MethodNotFound,
      message: e.msg
    )
    return $makeErrorResponse(id, error)
  except ValueError as e:
    let error = JsonRpcError(
      code: InvalidParams,
      message: e.msg
    )
    return $makeErrorResponse(id, error)
  except CatchableError as e:
    let error = JsonRpcError(
      code: InternalError,
      message: "Internal error: " & e.msg,
      data: %*{"type": $e.name}
    )
    return $makeErrorResponse(id, error)

proc runServer() =
  ## Main server loop - reads from stdin, writes to stdout
  # Disable buffering for real-time communication
  stdout.flushFile()

  while running:
    var line: string
    try:
      if not stdin.readLine(line):
        # EOF - exit gracefully
        break
    except IOError:
      break

    if line.len == 0:
      continue

    let response = processRequest(line)
    stdout.writeLine(response)
    stdout.flushFile()

  # Cleanup on exit
  if session != nil:
    session.destroy()

when isMainModule:
  runServer()
