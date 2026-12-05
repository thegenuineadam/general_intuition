use std::{
    collections::HashSet,
    env,
    io::Write,
    path::PathBuf,
    process::{Command, Stdio},
    time::Duration,
};

use anyhow::{Context, Result, bail};
use bytes::Bytes;
use policy_proto::{Modality, hid};
use policy_sdk::input::{ApplyError, DeviceSink};
use policy_sdk::video::{LatestFrame, VideoFormat, VideoFrame};
use policy_sdk::{Session, Target, Video};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpListener,
    sync::mpsc,
};

const MAX_PAYLOAD: usize = 64 * 1024 * 1024;

#[derive(Default)]
struct Args {
    port: u16,
    model: Option<String>,
    region: Option<String>,
    seconds: Option<u64>,
    instruction: Option<String>,
    actions: Option<PathBuf>,
}
impl Args {
    fn parse() -> Result<Self> {
        let mut a = Self {
            port: 7777,
            ..Self::default()
        };
        let mut it = env::args().skip(1);
        while let Some(flag) = it.next() {
            let mut value =
                || -> Result<String> { it.next().with_context(|| format!("{flag} needs a value")) };
            match flag.as_str() {
                "--port" => a.port = value()?.parse()?,
                "--model" => a.model = Some(value()?),
                "--region" => a.region = Some(value()?),
                "--seconds" => a.seconds = Some(value()?.parse()?),
                "--instruction" => a.instruction = Some(value()?),
                "--actions" => a.actions = Some(value()?.into()),
                "--help" | "-h" => {
                    println!(
                        "gi-rust-bridge [--port 7777] [--model ID] [--region REGION] [--seconds N] [--instruction TEXT] [--actions FILE]"
                    );
                    std::process::exit(0);
                }
                _ => bail!("unknown option: {flag}"),
            }
        }
        Ok(a)
    }
}

#[derive(Deserialize)]
struct Grant {
    addr: String,
    token: String,
    cert_pem: String,
}
#[derive(Deserialize)]
struct Created {
    id: String,
    model_id: String,
    #[serde(default)]
    region: Option<String>,
    policy_connection: Grant,
}
#[derive(Clone)]
struct HttpApi {
    key: String,
}
impl HttpApi {
    fn new() -> Result<Self> {
        if env::var_os("GI_API_KEY").is_none() {
            if let Ok(text) = std::fs::read_to_string(".env") {
                for line in text.lines().map(str::trim).filter(|l| !l.starts_with('#')) {
                    if let Some((k, v)) =
                        line.strip_prefix("export ").unwrap_or(line).split_once('=')
                    {
                        if k.trim() == "GI_API_KEY" {
                            unsafe {
                                env::set_var("GI_API_KEY", v.trim().trim_matches(['\'', '"']));
                            }
                        }
                    }
                }
            }
        }
        let key = env::var("GI_API_KEY")
            .context("GI_API_KEY is missing; put it in the root .env or export it")?;
        Ok(Self { key })
    }
    fn call(&self, method: &str, path: &str, body: Option<Value>) -> Result<Value> {
        // curl reads its config (including the bearer key) from stdin so the secret
        // never appears in command-line arguments or logs.
        let url = serde_json::to_string(&format!("https://api.generalintuition.com{path}"))?;
        let header = serde_json::to_string(&format!("Authorization: Bearer {}", self.key))?;
        let mut config = format!("url = {url}\nrequest = {method}\nheader = {header}\n");
        if let Some(body) = body {
            config.push_str(&format!(
                "header = \"Content-Type: application/json\"\ndata = {}\n",
                serde_json::to_string(&body.to_string())?
            ));
        }
        let mut child = Command::new("curl")
            .args(["-sS", "-w", "\\n%{http_code}", "--config", "-"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .context("curl is required to call the General Intuition API")?;
        child
            .stdin
            .take()
            .context("curl stdin unavailable")?
            .write_all(config.as_bytes())?;
        let out = child.wait_with_output()?;
        if !out.status.success() {
            bail!("curl failed: {}", String::from_utf8_lossy(&out.stderr));
        }
        let text = String::from_utf8_lossy(&out.stdout);
        let (body_text, code) = text
            .rsplit_once('\n')
            .context("curl returned no HTTP status")?;
        let status: u16 = code.trim().parse()?;
        if !(200..300).contains(&status) {
            bail!(
                "GI API returned HTTP {status}: {}",
                body_text.chars().take(500).collect::<String>()
            );
        }
        if body_text.trim().is_empty() {
            Ok(Value::Null)
        } else {
            Ok(serde_json::from_str(body_text)?)
        }
    }
    fn steer(&self, id: &str, text: Option<String>) -> Result<()> {
        for _ in 0..24 {
            let result = self.call(
                "PATCH",
                &format!("/v1/sessions/{id}/params"),
                Some(json!({"instructions": text})),
            );
            match result {
                Ok(_) => return Ok(()),
                Err(e) if e.to_string().contains("HTTP 409") => {
                    std::thread::sleep(Duration::from_millis(250))
                }
                Err(e) => return Err(e),
            }
        }
        bail!("GI did not accept the instruction after the client connected")
    }
    fn end(&self, id: &str) -> Result<()> {
        match self.call("DELETE", &format!("/v1/sessions/{id}"), None) {
            Ok(_) => Ok(()),
            Err(e) if e.to_string().contains("HTTP 404") || e.to_string().contains("HTTP 409") => {
                Ok(())
            }
            Err(e) => Err(e),
        }
    }
}

struct Output {
    tx: mpsc::UnboundedSender<Value>,
    log_actions: bool,
}
impl Output {
    fn send(&self, v: Value) {
        let _ = self.tx.send(v);
    }
}
struct Sink {
    output: Output,
    held: HashSet<u32>,
    axes: Vec<(u32, i32)>,
}
impl DeviceSink for Sink {
    fn apply(
        &mut self,
        buttons: &[u32],
        axes: &[(u32, i32)],
    ) -> std::result::Result<(), ApplyError> {
        let next: HashSet<u32> = buttons.iter().copied().collect();
        for usage in self.held.difference(&next) {
            self.button(*usage, false);
        }
        for usage in next.difference(&self.held) {
            self.button(*usage, true);
        }
        self.held = next;
        let (mut dx, mut dy) = (0, 0);
        let mut other_axes = Vec::new();
        for &(usage, value) in axes {
            let old = self
                .axes
                .iter()
                .find(|(u, _)| *u == usage)
                .map_or(0, |(_, v)| *v);
            let delta = value.wrapping_sub(old);
            if usage == hid::MOUSE_X {
                dx = delta;
            } else if usage == hid::MOUSE_Y {
                dy = delta;
            } else if delta != 0 {
                other_axes.push((usage, delta));
            }
        }
        if dx != 0 || dy != 0 {
            self.emit(json!({"type":"action","kind":"move","device":"mouse","dx":dx,"dy":dy}));
        }
        for (usage, delta) in other_axes {
            self.emit(json!({"type":"action","kind":"axis","device":"mouse","name":hid::describe(usage),"usage":usage,"delta":delta}));
        }
        self.axes = axes.to_vec();
        Ok(())
    }
}
impl Sink {
    fn emit(&self, message: Value) {
        if self.output.log_actions {
            eprintln!("[bridge] action: {}", message);
        }
        self.output.send(message);
    }
    fn button(&self, usage: u32, pressed: bool) {
        self.emit(json!({"type":"action","kind":"button","device":"input","name":hid::describe(usage),"usage":usage,"pressed":pressed}));
    }
}
impl Drop for Sink {
    fn drop(&mut self) {
        let held: Vec<_> = self.held.drain().collect();
        for usage in held {
            self.button(usage, false);
        }
    }
}

fn env_setting(name: &str, fallback: &str) -> String {
    env::var(name)
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| fallback.to_owned())
}
async fn write_json(w: &mut tokio::net::tcp::OwnedWriteHalf, value: &Value) -> Result<()> {
    w.write_all(serde_json::to_string(value)?.as_bytes())
        .await?;
    w.write_all(b"\n").await?;
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let args = Args::parse()?;
    let api = HttpApi::new()?;
    let model = args
        .model
        .unwrap_or_else(|| env_setting("GI_MODEL_ID", "london"));
    let region = args
        .region
        .or_else(|| env::var("GI_REGION").ok().filter(|s| !s.trim().is_empty()));
    let mut body = json!({"model_id": model});
    if let Some(region) = region {
        body["region"] = json!(region);
    }
    if let Some(file) = args.actions {
        let action_map: Value = serde_json::from_slice(&std::fs::read(file)?)?;
        body["params"] = json!({"game": action_map});
    }
    let created: Created = serde_json::from_value(api.call("POST", "/v1/sessions", Some(body))?)?;
    eprintln!(
        "[bridge] session {}: model {}, region {:?}",
        created.id, created.model_id, created.region
    );
    let grant = created.policy_connection;
    let connection = policy_sdk::connect(&Target {
        addr: grant.addr.clone(),
        token: grant.token,
        cert_pem: grant.cert_pem,
    })
    .await?;
    let spec = connection.spec.clone();
    let (video_name, width, height, fps) = spec
        .streams
        .streams()
        .first()
        .and_then(|s| match s.modality {
            Modality::Video { width, height } => {
                Some((s.name.clone(), width, height, s.sample_rate.get()))
            }
            _ => None,
        })
        .context("the model's first stream must be video")?;
    let screen = LatestFrame::new(VideoFormat { width, height });
    screen.set(VideoFrame {
        width,
        height,
        data: Bytes::from(vec![0; (width * height * 3) as usize]),
        at_ns: policy_sdk::clock::now_ns(),
    });
    let (tx, mut rx) = mpsc::unbounded_channel::<Value>();
    let output = Output {
        tx,
        log_actions: env::var("GI_LOG_ACTIONS")
            .is_ok_and(|v| v == "1" || v.eq_ignore_ascii_case("true")),
    };
    let mut builder = Session::builder().stream(video_name, Video::new(screen.clone()));
    for device in &spec.devices {
        builder = builder.device(
            device.name.clone(),
            Sink {
                output: Output {
                    tx: output.tx.clone(),
                    log_actions: output.log_actions,
                },
                held: HashSet::new(),
                axes: vec![],
            },
        );
    }
    let session = builder.start(connection)?;
    let hello = json!({"type":"hello","model_id":created.model_id,"video":{"width":width,"height":height,"fps":fps},
        "streams":spec.streams.streams().iter().map(|s| { let (w,h,modality)=match s.modality { Modality::Video{width,height}=>(Some(width),Some(height),"video"), Modality::Audio{..}=>(None,None,"audio")}; json!({"name":s.name,"modality":modality,"width":w,"height":h,"channels":match s.modality{Modality::Audio{channels}=>Some(channels),_=>None},"sample_rate":s.sample_rate.get()}) }).collect::<Vec<_>>(),
        "devices":spec.devices.iter().map(|d|json!({"name":d.name,"kind":hid::describe(d.kind),"axes":d.axes.iter().map(|u|hid::describe(*u)).collect::<Vec<_>>()})).collect::<Vec<_>>(),
        "decision_every_ms":spec.decision_period.as_millis(),"action_every_ms":spec.action_period.as_millis(),"delay_ms":spec.delay.as_millis(),"session_id":created.id});
    let listener = TcpListener::bind(("127.0.0.1", args.port)).await?;
    eprintln!(
        "[bridge] session running: model {}, video {}x{} @ {} Hz, Rust policy_sdk",
        created.model_id, width, height, fps
    );
    if let Some(instruction) = args.instruction.clone() {
        let api = api.clone();
        let session_id = created.id.clone();
        tokio::task::spawn_blocking(move || {
            if let Err(e) = api.steer(&session_id, Some(instruction)) {
                eprintln!("[bridge] instruction failed: {e}");
            }
        });
    }
    eprintln!("[bridge] listening on 127.0.0.1:{}", args.port);
    let (stream, addr) = listener.accept().await?;
    stream.set_nodelay(true)?;
    let (mut reader, mut writer) = stream.into_split();
    write_json(&mut writer, &hello).await?;
    eprintln!("[bridge] client attached from {addr}");
    let deadline = args
        .seconds
        .map(|s| tokio::time::Instant::now() + Duration::from_secs(s));
    let mut buf = Vec::with_capacity(64 * 1024);
    let mut ended_reason = "closed".to_string();
    loop {
        tokio::select! {
            Some(msg) = rx.recv() => write_json(&mut writer, &msg).await?,
            result = reader.read_buf(&mut buf) => {
                let n = result?; if n == 0 { ended_reason = "client disconnected".into(); break; }
                while buf.len() >= 5 {
                    let len = u32::from_be_bytes(buf[1..5].try_into()?) as usize;
                    if len > MAX_PAYLOAD { bail!("bridge payload too large: {len}"); }
                    if buf.len() < 5 + len { break; }
                    let kind = buf[0]; let payload = buf[5..5+len].to_vec(); buf.drain(..5+len);
                    match kind {
                        b'F' if payload.len() == (width*height*3) as usize => screen.set(VideoFrame { width, height, data: Bytes::from(payload), at_ns: policy_sdk::clock::now_ns() }),
                        b'F' => write_json(&mut writer, &json!({"type":"error","message":"frame dimensions do not match hello"})).await?,
                        b'S' => {
                            let api = api.clone();
                            let session_id = created.id.clone();
                            let instruction = if payload.is_empty() { None } else { Some(String::from_utf8_lossy(&payload).into_owned()) };
                            let tx = output.tx.clone();
                            tokio::task::spawn_blocking(move || {
                                if let Err(e) = api.steer(&session_id, instruction) {
                                    let _ = tx.send(json!({"type":"error","message":format!("steer failed: {e}")}));
                                }
                            });
                        },
                        b'R' => {
                            let api = api.clone();
                            let session_id = created.id.clone();
                            let tx = output.tx.clone();
                            tokio::task::spawn_blocking(move || {
                                if let Err(e) = api.call("POST", &format!("/v1/sessions/{session_id}/reset"), None) {
                                    let _ = tx.send(json!({"type":"error","message":format!("reset failed: {e}")}));
                                }
                            });
                        },
                        b'Q' => { ended_reason="client quit".into(); break; },
                        _ => write_json(&mut writer,&json!({"type":"error","message":"unknown bridge message"})).await?,
                    }
                }
            }
            _ = session.ended() => { ended_reason="policy session ended".into(); break; }
            _ = async { if let Some(d)=deadline { tokio::time::sleep_until(d).await } else { std::future::pending().await } } => { ended_reason="time limit reached".into(); break; }
        }
        if ended_reason != "closed" {
            break;
        }
    }
    session.close(ended_reason.as_bytes());
    let _ = write_json(&mut writer, &json!({"type":"release_all"})).await;
    let _ = write_json(&mut writer, &json!({"type":"end","reason":ended_reason})).await;
    let join_result = session.join().await;
    if let Err(e) = api.end(&created.id) {
        eprintln!("[bridge] could not end API session: {e}");
    }
    eprintln!("[bridge] session over: {ended_reason}");
    if let Err(e) = join_result {
        eprintln!("[bridge] policy session ended with error: {e}");
    }
    Ok(())
}
