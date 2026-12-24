module Main where

import Prelude

import Data.Int as Int
import Data.Maybe (Maybe(..), fromMaybe)
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Effect (Effect)
import Effect.Console (log)
import Effect.Ref as Ref
import Node.Buffer as Buffer
import Node.Encoding (Encoding(..))
import Node.EventEmitter (on_, once_)
import Node.HTTP as HTTP
import Node.HTTP.IncomingMessage as IM
import Node.HTTP.OutgoingMessage as OM
import Node.HTTP.Server as Server
import Node.HTTP.ServerResponse as SR
import Node.Net.Server as NetServer
import Node.Process as Process
import Node.Stream as Stream
import Task.Store as Store
import Task.Types (Task)

foreign import encodeTasksJson :: Array Task -> String
foreign import encodeTaskJson :: Task -> String
foreign import parseTitleJson :: String -> String
foreign import installShutdownHook :: Effect Unit -> Effect Unit

sendJson :: Int -> String -> _ -> Effect Unit
sendJson status body res = do
  SR.setStatusCode status res
  let om = SR.toOutgoingMessage res
  OM.setHeader "Content-Type" "application/json; charset=utf-8" om
  let out = OM.toWriteable om
  void $ Stream.writeString out UTF8 body
  Stream.end out

parseTaskId :: String -> Maybe Int
parseTaskId path =
  case String.stripPrefix (Pattern "/tasks/") path of
    Just rest -> Int.fromString rest
    Nothing -> Nothing

handleRequest :: Store.Store -> _ -> _ -> Effect Unit
handleRequest store req res = do
  let method = IM.method req
  let url = IM.url req
  chunksRef <- Ref.new []
  let readable = IM.toReadable req
  readable # on_ Stream.dataH \buf ->
    Ref.modify_ (_ <> [ buf ]) chunksRef
  readable # once_ Stream.endH do
    bufs <- Ref.read chunksRef
    body <- Buffer.toString UTF8 =<< Buffer.concat bufs
    case method, url of
      "GET", "/health" ->
        sendJson 200 "{\"ok\":true}" res
      "GET", "/tasks" -> do
        tasks <- Store.listTasks store
        sendJson 200 (encodeTasksJson tasks) res
      "POST", "/tasks" -> do
        let title = parseTitleJson body
        if title == "" then
          sendJson 400 "{\"error\":\"missing title\"}" res
        else do
          task <- Store.createTask store title
          sendJson 201 (encodeTaskJson task) res
      "PATCH", path -> case parseTaskId path of
        Just tid -> do
          mb <- Store.toggleTask store tid
          case mb of
            Just task -> sendJson 200 (encodeTaskJson task) res
            Nothing -> sendJson 404 "{\"error\":\"not found\"}" res
        Nothing -> sendJson 404 "{\"error\":\"not found\"}" res
      "DELETE", path -> case parseTaskId path of
        Just tid -> do
          ok <- Store.deleteTask store tid
          if ok then sendJson 200 "{\"deleted\":true}" res
          else sendJson 404 "{\"error\":\"not found\"}" res
        Nothing -> sendJson 404 "{\"error\":\"not found\"}" res
      _, _ ->
        sendJson 404 "{\"error\":\"not found\"}" res

main :: Effect Unit
main = do
  portStr <- Process.lookupEnv "PORT"
  dbPath <- fromMaybe ":memory:" <$> Process.lookupEnv "DB_PATH"
  let port = fromMaybe 8787 (Int.fromString =<< portStr)
  store <- Store.open dbPath
  server <- HTTP.createServer
  server # on_ Server.requestH (handleRequest store)
  let netServer = Server.toNetServer server
  netServer # once_ NetServer.listeningH do
    addr <- NetServer.addressTcp netServer
    let boundPort = case addr of
          Just a -> a.port
          Nothing -> port
    log ("READY:" <> show boundPort)
  installShutdownHook do
    Server.closeAllConnections server
    NetServer.close netServer
    Store.close store
  NetServer.listenTcp netServer { host: "127.0.0.1", port }
