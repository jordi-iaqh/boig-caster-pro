// Exercise the real relay handler offline. Replace the websocket transport with local pipes.
import {spawn} from "node:child_process";
import {createInterface} from "node:readline";
import {Bridge} from "../../relay/src/worker.js";
if(!process.env.BC_MCP_SOCKET?.endsWith("/isolated-qa/mcp.sock"))throw Error("QA only");
const helper=spawn(process.argv[2],[],{stdio:["pipe","pipe","inherit"]});
const socket={send:data=>helper.stdin.write(JSON.stringify(JSON.parse(data).msg)+"\n")};
const bridge=new Bridge({storage:Object.assign(new Map(),{put:Map.prototype.set}),getWebSockets:()=>[socket]});
createInterface({input:helper.stdout}).on("line",line=>bridge.webSocketMessage(socket,JSON.stringify({t:"rpc",msg:JSON.parse(line)})));
for await(const line of createInterface({input:process.stdin})){
 const response=await bridge.fetch(new Request("https://localhost/mcp/isolated-test",{method:"POST",body:line}));
 console.log(await response.text());
}
helper.stdin.end();
