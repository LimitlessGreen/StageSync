//! Zeichnen mit wgpu (Vulkan, Metal, DirectX 12, OpenGL): Ebenen auf Leinwände, Leinwände auf Ausgänge.

use crate::source::{Frame, Rgba};
use crate::warp;
use serde_json::Value;
use wgpu::*;

pub const STAGE_FORMAT: TextureFormat = TextureFormat::Rgba16Float;
pub const SHOT_FORMAT: TextureFormat = TextureFormat::Rgba8Unorm;

pub struct Gpu {
    pub instance: Instance,
    pub adapter: Adapter,
    pub device: Device,
    pub queue: Queue,
    pub max: u32,
    smp: Sampler,
    layer_bgl: BindGroupLayout,
    /// je Mischart
    layer_pipes: Vec<RenderPipeline>,
    out_bgl: BindGroupLayout,
    out_shader: ShaderModule,
    out_layout: PipelineLayout,
    out_pipes: Vec<(TextureFormat, RenderPipeline)>,
    white: TextureView,
}

pub const BLENDS: [&str; 4] = ["", "add", "screen", "multiply"];

fn tex(d: &Device, w: u32, h: u32, format: TextureFormat, mips: u32, usage: TextureUsages) -> Texture {
    d.create_texture(&TextureDescriptor {
        label: None, size: Extent3d { width: w.max(1), height: h.max(1), depth_or_array_layers: 1 }, mip_level_count: mips, sample_count: 1,
        dimension: TextureDimension::D2, format, usage, view_formats: &[],
        texture_binding_view_dimension: None,
    })
}

fn view(t: &Texture) -> TextureView {
    t.create_view(&TextureViewDescriptor::default())
}

fn write(q: &Queue, t: &Texture, mip: u32, w: u32, h: u32, bpp: u32, data: &[u8]) {
    q.write_texture(TexelCopyTextureInfo { texture: t, mip_level: mip, origin: Origin3d::ZERO, aspect: TextureAspect::All }, data,
                    TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(w * bpp), rows_per_image: Some(h) },
                    Extent3d { width: w, height: h, depth_or_array_layers: 1 });
}

/// Bild einer Quelle auf der Grafikkarte
pub struct Picture {
    planes: Vec<Texture>,
    bind: BindGroup,
    uni: Buffer,
    /// Größe in quadratischen Bildpunkten
    pub w: f64,
    pub h: f64,
    /// Art und Wertebereich für den Schattierer, siehe `layer.wgsl`
    kind: f32,
    full: f32,
    size: (usize, usize),
}

/// Lage und Farbe einer Ebene zu einem Zeitpunkt
#[derive(Clone, Debug)]
pub struct Look {
    pub x: f64,
    pub y: f64,
    pub scale: f64,
    pub rot: f64,
    pub hue: f64,
    pub opacity: f64,
    pub bright: f64,
    pub contrast: f64,
    pub sat: f64,
    pub fit: String,
    pub crop: [f64; 4],
    pub blend: usize,
    pub matrix: f64,
    pub fill: [f32; 4],
}

impl Look {
    /// Werte für den Schattierer; `pw`×`ph` = Größe der Quelle, `w`×`h` = Leinwand
    fn uniform(&self, pw: f64, ph: f64, w: f64, h: f64, kind: f32, full: f32) -> [f32; 24] {
        let c = self.crop;
        let (cw, ch) = ((pw * (c[2] - c[0])).max(1.0), (ph * (c[3] - c[1])).max(1.0));
        let (sx, sy) = match self.fit.as_str() {
            "stretch" => (w / cw, h / ch),
            "cover" => ((w / cw).max(h / ch), (w / cw).max(h / ch)),
            "orig" => (1.0, 1.0),
            _ => ((w / cw).min(h / ch), (w / cw).min(h / ch)),
        };
        let (bw, bh) = (cw * sx * self.scale, ch * sy * self.scale);
        let (sin, cos) = self.rot.to_radians().sin_cos();
        // Rechteck → Bildpunkte → −1…1, y nach oben
        let (kx, ky) = (2.0 / w, -2.0 / h);
        let m = [bw * cos * kx, -bh * sin * kx, 2.0 * self.x, bw * sin * ky, bh * cos * ky, -2.0 * self.y];
        [m[0] as f32, m[1] as f32, m[2] as f32, 0.0, m[3] as f32, m[4] as f32, m[5] as f32, 0.0,
         c[0] as f32, c[1] as f32, c[2] as f32, c[3] as f32,
         self.opacity as f32, self.bright as f32, self.contrast as f32, self.sat as f32,
         self.hue.to_radians() as f32, kind, self.matrix as f32, full,
         self.fill[0], self.fill[1], self.fill[2], self.fill[3]]
    }
}

/// Leinwand: hierauf werden die Ebenen gemischt
pub struct Stage {
    pub id: String,
    pub name: String,
    pub w: u32,
    pub h: u32,
    pub view: TextureView,
}

/// Ausgang: Netz, Maske und Einstellungen auf der Grafikkarte
pub struct OutPlan {
    verts: Buffer,
    idx: Buffer,
    count: u32,
    uni: Buffer,
    bind: BindGroup,
    vals: [f32; 12],
}

impl Gpu {
    pub fn new(instance: Instance, surface: Option<&Surface>) -> Result<Gpu, String> {
        let pick = |fallback: bool| pollster::block_on(instance.request_adapter(&RequestAdapterOptions {
            power_preference: PowerPreference::HighPerformance, force_fallback_adapter: fallback, compatible_surface: surface,
            ..Default::default()
        }));
        let soft = std::env::var("SC80_VIDEO_SOFT").is_ok_and(|v| v == "1");
        let adapter = pick(soft).or_else(|_| pick(!soft)).map_err(|e| format!("keine Grafikausgabe gefunden: {e}"))?;
        let have = adapter.limits();
        let mut limits = Limits::downlevel_webgl2_defaults().using_resolution(have.clone());
        limits.max_texture_dimension_2d = have.max_texture_dimension_2d.min(16384);
        let (device, queue) = pollster::block_on(adapter.request_device(&DeviceDescriptor { required_limits: limits, ..Default::default() }))
            .map_err(|e| e.to_string())?;
        // ein Fehler der Grafik soll im Protokoll stehen, aber die Ausgabe nicht beenden
        device.on_uncaptured_error(std::sync::Arc::new(|e: wgpu::Error| eprintln!("[bild] Grafik: {e}")));
        let smp = device.create_sampler(&SamplerDescriptor {
            mag_filter: FilterMode::Linear, min_filter: FilterMode::Linear, mipmap_filter: MipmapFilterMode::Linear, ..Default::default()
        });
        let t = |n: u32| BindGroupLayoutEntry {
            binding: n, visibility: ShaderStages::FRAGMENT, count: None,
            ty: BindingType::Texture { sample_type: TextureSampleType::Float { filterable: true }, view_dimension: TextureViewDimension::D2, multisampled: false },
        };
        let base = [
            BindGroupLayoutEntry { binding: 0, visibility: ShaderStages::VERTEX_FRAGMENT, count: None,
                                   ty: BindingType::Buffer { ty: BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None } },
            BindGroupLayoutEntry { binding: 1, visibility: ShaderStages::FRAGMENT, count: None, ty: BindingType::Sampler(SamplerBindingType::Filtering) },
        ];
        let bgl = |n: u32| device.create_bind_group_layout(&BindGroupLayoutDescriptor {
            label: None, entries: &base.iter().cloned().chain((2..2 + n).map(t)).collect::<Vec<_>>(),
        });
        let (layer_bgl, out_bgl) = (bgl(4), bgl(2));
        let layout = |b: &BindGroupLayout| device.create_pipeline_layout(&PipelineLayoutDescriptor {
            label: None, bind_group_layouts: &[Some(b)], ..Default::default()
        });
        let shader = device.create_shader_module(ShaderModuleDescriptor { label: Some("ebene"), source: ShaderSource::Wgsl(include_str!("layer.wgsl").into()) });
        let out_shader = device.create_shader_module(ShaderModuleDescriptor { label: Some("ausgang"), source: ShaderSource::Wgsl(include_str!("output.wgsl").into()) });
        let (layer_layout, out_layout) = (layout(&layer_bgl), layout(&out_bgl));
        let part = |src: BlendFactor, dst: BlendFactor| BlendComponent { src_factor: src, dst_factor: dst, operation: BlendOperation::Add };
        let layer_pipes = BLENDS.iter().map(|b| {
            use BlendFactor::*;
            let color = match *b {
                "add" => part(One, One),
                "screen" => part(One, OneMinusSrc),
                "multiply" => part(Dst, OneMinusSrcAlpha),
                _ => part(One, OneMinusSrcAlpha),
            };
            device.create_render_pipeline(&RenderPipelineDescriptor {
                label: Some("ebene"), layout: Some(&layer_layout),
                vertex: VertexState { module: &shader, entry_point: Some("vs"), compilation_options: Default::default(), buffers: &[] },
                primitive: Default::default(), depth_stencil: None, multisample: Default::default(),
                fragment: Some(FragmentState { module: &shader, entry_point: Some("fs"), compilation_options: Default::default(), targets: &[Some(ColorTargetState {
                    format: STAGE_FORMAT, blend: Some(BlendState { color, alpha: part(One, OneMinusSrcAlpha) }), write_mask: ColorWrites::ALL,
                })] }),
                multiview_mask: None, cache: None,
            })
        }).collect();
        let dot = tex(&device, 1, 1, TextureFormat::R8Unorm, 1, TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST);
        write(&queue, &dot, 0, 1, 1, 1, &[255]);
        let max = device.limits().max_texture_dimension_2d;
        Ok(Gpu { white: view(&dot), instance, adapter, device, queue, max, smp, layer_bgl, layer_pipes, out_bgl, out_shader, out_layout, out_pipes: Vec::new() })
    }

    pub fn name(&self) -> String {
        let i = self.adapter.get_info();
        format!("{} ({:?})", i.name, i.backend)
    }

    fn buffer(&self, size: usize, usage: BufferUsages, data: &[u8]) -> Buffer {
        let b = self.device.create_buffer(&BufferDescriptor { label: None, size: size as u64, usage: usage | BufferUsages::COPY_DST, mapped_at_creation: false });
        self.queue.write_buffer(&b, 0, data);
        b
    }

    pub fn stage(&self, id: &str, name: &str, w: u32, h: u32) -> Stage {
        let (w, h) = (w.min(self.max), h.min(self.max));
        let t = tex(&self.device, w, h, STAGE_FORMAT, 1, TextureUsages::TEXTURE_BINDING | TextureUsages::RENDER_ATTACHMENT);
        Stage { id: id.into(), name: name.into(), w, h, view: view(&t) }
    }

    fn picture(&self, planes: Vec<Texture>, size: (usize, usize), w: f64, h: f64, kind: f32, full: bool) -> Picture {
        let uni = self.buffer(96, BufferUsages::UNIFORM, &[0; 96]);
        let views: Vec<TextureView> = planes.iter().map(view).collect();
        let v = |i: usize| BindGroupEntry { binding: 2 + i as u32, resource: BindingResource::TextureView(views.get(i).unwrap_or(&self.white)) };
        let bind = self.device.create_bind_group(&BindGroupDescriptor { label: None, layout: &self.layer_bgl, entries: &[
            BindGroupEntry { binding: 0, resource: uni.as_entire_binding() },
            BindGroupEntry { binding: 1, resource: BindingResource::Sampler(&self.smp) }, v(0), v(1), v(2), v(3),
        ] });
        Picture { planes, bind, uni, w, h, kind, full: full as u8 as f32, size }
    }

    pub fn fill(&self) -> Picture {
        self.picture(Vec::new(), (1, 1), 1.0, 1.0, 3.0, false)
    }

    /// Standbild mit Verkleinerungsstufen, damit große Fotos nicht flimmern
    pub fn still(&self, i: &Rgba) -> Picture {
        let mips = (i.w.max(i.h) as f32).log2().floor() as u32 + 1;
        let t = tex(&self.device, i.w, i.h, TextureFormat::Rgba8Unorm, mips, TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST);
        write(&self.queue, &t, 0, i.w, i.h, 4, &i.data);
        let (mut w, mut h) = (i.w as usize, i.h as usize);
        let mut last: Option<Vec<u8>> = None;
        for m in 1..mips {
            let (nw, nh) = ((w / 2).max(1), (h / 2).max(1));
            let d = {
                let src = last.as_deref().unwrap_or(&i.data);
                let mut d = vec![0u8; nw * nh * 4];
                for y in 0..nh {
                    for x in 0..nw {
                        // Farbe nach Deckkraft gewichten, sonst bluten durchsichtige Ränder hinein
                        let (mut c, mut a) = ([0u32; 3], 0u32);
                        for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                            let p = &src[((y * 2 + dy).min(h - 1) * w + (x * 2 + dx).min(w - 1)) * 4..][..4];
                            a += p[3] as u32;
                            (0..3).for_each(|k| c[k] += p[k] as u32 * p[3] as u32);
                        }
                        let o = &mut d[(y * nw + x) * 4..][..4];
                        (0..3).for_each(|k| o[k] = if a > 0 { (c[k] / a) as u8 } else { 0 });
                        o[3] = (a / 4) as u8;
                    }
                }
                d
            };
            write(&self.queue, &t, m, nw as u32, nh as u32, 4, &d);
            (w, h) = (nw, nh);
            last = Some(d);
        }
        self.picture(vec![t], (i.w as usize, i.h as usize), i.w as f64, i.h as f64, 0.0, false)
    }

    /// Filmbild hochladen; das Bild auf der Karte wird wiederverwendet, solange die Größe gleich bleibt
    pub fn frame(&self, old: Option<Picture>, f: &Frame) -> Picture {
        let m = &f.fmt;
        let ((w, h), (cw, ch)) = ((m.w, m.h), m.chroma());
        let kind = if m.alpha { 2.0 } else { 1.0 };
        let p = match old.filter(|p| p.size == (w, h) && p.kind == kind) {
            Some(mut p) => {
                p.full = m.full as u8 as f32;
                p
            }
            None => {
                let t = |w: usize, h: usize| tex(&self.device, w as u32, h as u32, TextureFormat::R8Unorm, 1, TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST);
                let mut v = vec![t(w, h), t(cw, ch), t(cw, ch)];
                if m.alpha {
                    v.push(t(w, h));
                }
                self.picture(v, (w, h), w as f64 * m.par, h as f64, kind, m.full)
            }
        };
        let mut at = 0;
        for (t, (w, h)) in p.planes.iter().zip([(w, h), (cw, ch), (cw, ch), (w, h)]) {
            write(&self.queue, t, 0, w as u32, h as u32, 1, &f.data[at..at + w * h]);
            at += w * h;
        }
        p
    }

    /// Leinwand neu malen: Ebenen von hinten nach vorn
    pub fn paint(&self, enc: &mut CommandEncoder, s: &Stage, layers: &[(&Picture, Look)]) {
        for (p, l) in layers {
            let v = l.uniform(p.w, p.h, s.w as f64, s.h as f64, p.kind, p.full);
            self.queue.write_buffer(&p.uni, 0, bytemuck::cast_slice(&v));
        }
        let mut pass = pass(enc, &s.view);
        for (p, l) in layers {
            pass.set_pipeline(&self.layer_pipes[l.blend]);
            pass.set_bind_group(0, &p.bind, &[]);
            pass.draw(0..6, 0..1);
        }
    }

    pub fn plan(&self, o: &Value, stage: &Stage) -> OutPlan {
        let (v, i) = warp::mesh(o);
        let (vb, ib): (&[u8], &[u8]) = (bytemuck::cast_slice(&v), bytemuck::cast_slice(&i));
        let n = |k: &str, i: usize, d: f64| o[k].get(i).and_then(Value::as_f64).unwrap_or(d) as f32;
        let f = |k: &str, d: f64| o[k].as_f64().unwrap_or(d) as f32;
        let vals = [n("src", 0, 0.0), n("src", 1, 0.0), n("src", 2, 1.0), n("src", 3, 1.0), n("edge", 0, 0.0), n("edge", 1, 0.0), n("edge", 2, 0.0),
                    n("edge", 3, 0.0), f("edgeGamma", 2.2), f("bright", 1.0), f("gamma", 1.0), 0.0];
        let uni = self.buffer(48, BufferUsages::UNIFORM, bytemuck::cast_slice(&vals));
        let mask = o["masks"].as_array().filter(|m| !m.is_empty()).map(|_| {
            let (w, h) = (960u32, 540u32);
            let t = tex(&self.device, w, h, TextureFormat::R8Unorm, 1, TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST);
            write(&self.queue, &t, 0, w, h, 1, &warp::mask(o, w as usize, h as usize));
            view(&t)
        });
        let bind = self.device.create_bind_group(&BindGroupDescriptor { label: None, layout: &self.out_bgl, entries: &[
            BindGroupEntry { binding: 0, resource: uni.as_entire_binding() },
            BindGroupEntry { binding: 1, resource: BindingResource::Sampler(&self.smp) },
            BindGroupEntry { binding: 2, resource: BindingResource::TextureView(&stage.view) },
            BindGroupEntry { binding: 3, resource: BindingResource::TextureView(mask.as_ref().unwrap_or(&self.white)) },
        ] });
        OutPlan { verts: self.buffer(vb.len(), BufferUsages::VERTEX, vb), idx: self.buffer(ib.len(), BufferUsages::INDEX, ib), count: i.len() as u32,
                  uni, bind, vals }
    }

    /// Ausgang zeichnen. `format` des Ziels bestimmt die Rechenkette.
    pub fn show(&mut self, enc: &mut CommandEncoder, target: &TextureView, format: TextureFormat, p: &OutPlan) {
        if !self.out_pipes.iter().any(|x| x.0 == format) {
            let pipe = self.device.create_render_pipeline(&RenderPipelineDescriptor {
                label: Some("ausgang"), layout: Some(&self.out_layout),
                vertex: VertexState { module: &self.out_shader, entry_point: Some("vs"), compilation_options: Default::default(), buffers: &[Some(VertexBufferLayout {
                    array_stride: 16, step_mode: VertexStepMode::Vertex, attributes: &vertex_attr_array![0 => Float32x2, 1 => Float32x2],
                })] },
                primitive: Default::default(), depth_stencil: None, multisample: Default::default(),
                fragment: Some(FragmentState { module: &self.out_shader, entry_point: Some("fs"), compilation_options: Default::default(),
                                               targets: &[Some(format.into())] }),
                multiview_mask: None, cache: None,
            });
            self.out_pipes.push((format, pipe));
        }
        let mut v = p.vals;
        v[11] = (format.remove_srgb_suffix() != format) as u8 as f32;
        self.queue.write_buffer(&p.uni, 0, bytemuck::cast_slice(&v));
        let mut pass = pass(enc, target);
        pass.set_pipeline(&self.out_pipes.iter().find(|x| x.0 == format).unwrap().1);
        pass.set_bind_group(0, &p.bind, &[]);
        pass.set_vertex_buffer(0, p.verts.slice(..));
        pass.set_index_buffer(p.idx.slice(..), IndexFormat::Uint32);
        pass.draw_indexed(0..p.count, 0, 0..1);
    }

    /// Ausgang in ein Bild im Arbeitsspeicher zeichnen
    pub fn shot(&mut self, p: &OutPlan, w: u32, h: u32) -> Vec<u8> {
        let t = tex(&self.device, w, h, SHOT_FORMAT, 1, TextureUsages::RENDER_ATTACHMENT | TextureUsages::COPY_SRC);
        let row = (w * 4).next_multiple_of(256);
        let b = self.device.create_buffer(&BufferDescriptor { label: None, size: (row * h) as u64, usage: BufferUsages::COPY_DST | BufferUsages::MAP_READ,
                                                              mapped_at_creation: false });
        let mut enc = self.device.create_command_encoder(&Default::default());
        self.show(&mut enc, &view(&t), SHOT_FORMAT, p);
        enc.copy_texture_to_buffer(t.as_image_copy(), TexelCopyBufferInfo { buffer: &b, layout: TexelCopyBufferLayout {
            offset: 0, bytes_per_row: Some(row), rows_per_image: Some(h) } }, t.size());
        self.queue.submit([enc.finish()]);
        b.slice(..).map_async(MapMode::Read, |_| {});
        if self.device.poll(PollType::wait_indefinitely()).is_err() {
            return vec![0; (w * h * 4) as usize];
        }
        let Ok(d) = b.slice(..).get_mapped_range() else { return vec![0; (w * h * 4) as usize] };
        d.chunks(row as usize).flat_map(|r| r[..(w * 4) as usize].iter().copied()).collect()
    }
}

fn pass<'a>(enc: &'a mut CommandEncoder, v: &TextureView) -> RenderPass<'a> {
    enc.begin_render_pass(&RenderPassDescriptor {
        color_attachments: &[Some(RenderPassColorAttachment { view: v, depth_slice: None, resolve_target: None,
                                                              ops: Operations { load: LoadOp::Clear(Color::BLACK), store: StoreOp::Store } })],
        ..Default::default()
    })
}
