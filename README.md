# Skia-Alive-GPU-FormParticleizer v0.1 Prototype  

**Another mad scientist experiment.** Instead of building new custom GPU particle components from scratch(like in [Skia-GPU-Alive-Particle-Components](https://github.com/LaMitaOne/Skia-GPU-Alive-Particle-Components)   ), we just particleize the *entire* existing FireMonkey (FMX) form — turning every standard control (`TButton`, `TMemo`, `TStringGrid`, `TTreeView`, `TCheckBox`, `TRadioButton`, `TProgressBar`, `TComboBox`, `TImage`) into a live, interactive OpenGL 4.3 compute-shader particle field.

Drop a single `TFormParticleizer` onto any standard FMX form, and every visible pixel of your UI maps **1:1 to a GPU particle** with zero upper particle cap — while the real controls stay 100% interactive underneath (typing, text selection, grid navigation, scrolling, clicks, and hover states).
            
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/Skia-Alive-GPU-FormParticleizer)    
    
https://github.com/user-attachments/assets/8ca31011-8e20-429f-971b-ba26c593f5ed
          
<img height="250" alt="particles" src="https://github.com/user-attachments/assets/34206572-a8a2-4088-9f30-f2986d433b38" />
  
<img height="250" alt="fmx" src="https://github.com/user-attachments/assets/4a24a607-d2c5-4ced-93ce-df1ff312e934" />
   
Sample Video: https://youtu.be/0_-Enr-D4Ig     








  
---  
  
## Features (v0.1)  
  
* **Drop-In Form Particleization:** Works out of the box with standard Delphi FMX controls — no custom widget rewrites required.  
* **1:1 Pixel-to-Particle Mapping & Razor-Sharp Text:** Two-pass barrier-synchronized compute shader rendering (`uRenderPass = 0 / 1`) keeps control surfaces solid and text, icons, checkboxes, and grid lines crystal clear at rest.
* **5 Interactive Mouse Hover Modes:**  
  * `pheRepelWave` — Animated cyan/violet energy ripples & ambient dust swirl  
  * `pheMagnetPull` — Magnetic ambient particle attraction & soft cyan aura  
  * `pheVortexSwirl` — Rotating prism rainbow swirl around the cursor  
  * `pheGlowOnly` — Heatmap luminance scanner + smooth LED edge runner  
  * `pheLiquidWarp` — Organic turbulence & water-lens particle distortion under the mouse  
* **Background Particle & Powder Physics (`TParticleBackgroundEffect`):**  
  * `pbeFlowField` — Curl-noise fluid particle streams  
  * `pbeStarfield` / `pbeMatrixRain` — Ambient starfield & digital rain  
  * `pbeSnowMelt` *(Winter Edition)* — Falling snowflakes settle on the top edges of "hot" UI controls, heat up (faster near the mouse cursor), melt into cyan water drops, and flow sideways down the control edges!
  * `pbeNone` — Pure UI particle mode without ambient background dust  
* **Dynamic Spawn, Despawn & Move Animations:** Hiding, showing, or moving controls dissolves them into smoke/explosions (`pdeExplodeOut`, `pdeSmokeDissolve`) and re-forms them from particles (`pseSwarmIn`, `psePixelDrop`), with zero-rebuild live updates for `TProgressBar`, `TMemo` text selections, and `TStringGrid` cells.
* **Zero-Install Demo:** Compiled Windows executable included in Releases — no third-party component installation needed.  
  
---  
  
## Quick Start  
  
Drop `TFormParticleizer` onto your FMX form (or create it in code) and enable it:

```delphi
uses
  SkiaAliveGPUFormParticleizer;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  FOverlay := TFormParticleizer.Create(Self);
  FOverlay.Parent := Self;
  FOverlay.Align := TAlignLayout.Client;
  FOverlay.HitTest := False;
  FOverlay.OverlayScanIntervalMS := 16;
  FOverlay.HideUnderlyingControls := False;
  FOverlay.BringToFront;
  RegisterTree(Self);
  FOverlay.InitGL;
end;
```  

---  
  
## Requirements  
   
* **Delphi 11 / 12 / 13** (FireMonkey / FMX, Windows)
* **Skia4Delphi** (built into modern Delphi versions)
* **GPU with OpenGL 4.3+** (Compute Shader & SSBO support)

---

Zipped exe and sample project included   
