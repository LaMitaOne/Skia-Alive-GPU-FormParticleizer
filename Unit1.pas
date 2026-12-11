unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.Memo.Types,
  FMX.ScrollBox, FMX.Memo, FMX.StdCtrls, FMX.Controls.Presentation,
  System.TypInfo, SkiaAliveGPUFormParticleizer, System.Rtti, FMX.Grid.Style, FMX.Layouts,
  FMX.ExtCtrls, FMX.Grid, FMX.Edit, FMX.ComboEdit, FMX.TreeView, FMX.ListBox;

type
  TForm1 = class(TForm)
    Button1: TButton;
    TrackBar1: TTrackBar;
    ProgressBar1: TProgressBar;
    Memo1: TMemo;
    Button2: TButton;
    CheckBox1: TCheckBox;
    StringGrid1: TStringGrid;
    Timer1: TTimer;
    ImageViewer1: TImageViewer;
    cbParticleBackgroundEffect: TComboEdit;
    cbParticleSpawnEffect: TComboEdit;
    cbParticleDespawnEffect: TComboEdit;
    cbParticleHoverEffect: TComboEdit;
    cbParticleMorphEffect: TComboEdit;
    cbParticleUIStyle: TComboEdit;
    TreeView1: TTreeView;
    RadioButton1: TRadioButton;
    RadioButton2: TRadioButton;
    CheckBox2: TCheckBox;
    procedure FormCreate(Sender: TObject);
    procedure Button1Click(Sender: TObject);
    procedure TrackBar1Change(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
    procedure Button2Click(Sender: TObject);
    procedure EffectComboChange(Sender: TObject);
  private
    FOverlay: TFormParticleizer;
  public
  end;

var
  Form1: TForm1;

implementation
{$R *.fmx}

procedure TForm1.Button2Click(Sender: TObject);
begin
  FOverlay.Visible := not FOverlay.Visible;
  FOverlay.Active := FOverlay.Visible;
end;

procedure TForm1.FormCreate(Sender: TObject);
var
  RootNode, SubNode: TTreeViewItem;
  Col: TStringColumn;
  R, I, J: Integer;
begin
  // Sample text for Memo1
  Memo1.Lines.Clear;
  Memo1.Lines.Add('GPU Particle Overlay - Live Demo');
  Memo1.Lines.Add('----------------------------------------');
  Memo1.Lines.Add('Every pixel of this memo is mapped 1:1');
  Memo1.Lines.Add('to an interactive GPU particle.');
  Memo1.Lines.Add('');
  Memo1.Lines.Add('• Move mouse: Particles react in real time');
  Memo1.Lines.Add('• Button1: Toggle Memo visibility (Smoke)');
  Memo1.Lines.Add('• TrackBar1: Live Progressbar update without rebuild');
  // Columns & sample data for StringGrid1
  StringGrid1.ClearColumns;
  Col := TStringColumn.Create(StringGrid1);
  Col.Header := 'ID';
  Col.Width := 50;
  StringGrid1.AddObject(Col);
  Col := TStringColumn.Create(StringGrid1);
  Col.Header := 'Control';
  Col.Width := 140;
  StringGrid1.AddObject(Col);
  Col := TStringColumn.Create(StringGrid1);
  Col.Header := 'Status';
  Col.Width := 100;
  StringGrid1.AddObject(Col);
  Col := TStringColumn.Create(StringGrid1);
  Col.Header := 'Particles';
  Col.Width := 90;
  StringGrid1.AddObject(Col);
  StringGrid1.RowCount := 8;
  for R := 0 to StringGrid1.RowCount - 1 do
  begin
    StringGrid1.Cells[0, R] := Format('#%.2d', [R + 1]);
    StringGrid1.Cells[1, R] := Format('Control_Item_%d', [R + 1]);
    if (R mod 2) = 0 then
      StringGrid1.Cells[2, R] := 'Active'
    else
      StringGrid1.Cells[2, R] := 'Ready';
    StringGrid1.Cells[3, R] := Format('%d px', [(R + 1) * 4250]);
  end;
  // 1. Background Effects
  cbParticleBackgroundEffect.Items.Clear;
  for I := Ord(Low(TParticleBackgroundEffect)) to Ord(High(TParticleBackgroundEffect)) do
    cbParticleBackgroundEffect.Items.Add(GetEnumName(TypeInfo(TParticleBackgroundEffect), I));
  cbParticleBackgroundEffect.ItemIndex := 4;
  cbParticleBackgroundEffect.OnChange := EffectComboChange;
  // 2. Spawn Effects
  cbParticleSpawnEffect.Items.Clear;
  for I := Ord(Low(TParticleSpawnEffect)) to Ord(High(TParticleSpawnEffect)) do
    cbParticleSpawnEffect.Items.Add(GetEnumName(TypeInfo(TParticleSpawnEffect), I));
  cbParticleSpawnEffect.ItemIndex := 0;
  cbParticleSpawnEffect.OnChange := EffectComboChange;
  // 3. Despawn Effects
  cbParticleDespawnEffect.Items.Clear;
  for I := Ord(Low(TParticleDespawnEffect)) to Ord(High(TParticleDespawnEffect)) do
    cbParticleDespawnEffect.Items.Add(GetEnumName(TypeInfo(TParticleDespawnEffect), I));
  cbParticleDespawnEffect.ItemIndex := 0;
  cbParticleDespawnEffect.OnChange := EffectComboChange;
  // 4. Hover Effects
  cbParticleHoverEffect.Items.Clear;
  for I := Ord(Low(TParticleHoverEffect)) to Ord(High(TParticleHoverEffect)) do
    cbParticleHoverEffect.Items.Add(GetEnumName(TypeInfo(TParticleHoverEffect), I));
  cbParticleHoverEffect.ItemIndex := 1;
  cbParticleHoverEffect.OnChange := EffectComboChange;
  // 5. Morph Effects
  cbParticleMorphEffect.Items.Clear;
  for I := Ord(Low(TParticleMorphEffect)) to Ord(High(TParticleMorphEffect)) do
    cbParticleMorphEffect.Items.Add(GetEnumName(TypeInfo(TParticleMorphEffect), I));
  cbParticleMorphEffect.ItemIndex := 0;
  cbParticleMorphEffect.OnChange := EffectComboChange;
  // 6. UI Styles
  cbParticleUIStyle.Items.Clear;
  for I := Ord(Low(TParticleUIStyle)) to Ord(High(TParticleUIStyle)) do
    cbParticleUIStyle.Items.Add(GetEnumName(TypeInfo(TParticleUIStyle), I));
  cbParticleUIStyle.ItemIndex := 0;
  cbParticleUIStyle.OnChange := EffectComboChange;
  // Sample items for TreeView1
  for I := 1 to 3 do
  begin
    RootNode := TTreeViewItem.Create(TreeView1);
    RootNode.Text := Format('Category %d', [I]);
    RootNode.Parent := TreeView1;
    RootNode.IsExpanded := True;
    for J := 1 to 3 do
    begin
      SubNode := TTreeViewItem.Create(TreeView1);
      SubNode.Text := Format('Node %d.%d - Active', [I, J]);
      SubNode.Parent := RootNode;
    end;
  end;
  Timer1.Enabled := True;
end;

procedure TForm1.EffectComboChange(Sender: TObject);
begin
  if not Assigned(FOverlay) then
    Exit;
  if (Sender = cbParticleBackgroundEffect) and (cbParticleBackgroundEffect.ItemIndex >= 0) then
    FOverlay.BackgroundEffect := TParticleBackgroundEffect(cbParticleBackgroundEffect.ItemIndex)
  else if (Sender = cbParticleSpawnEffect) and (cbParticleSpawnEffect.ItemIndex >= 0) then
    FOverlay.SpawnEffect := TParticleSpawnEffect(cbParticleSpawnEffect.ItemIndex)
  else if (Sender = cbParticleDespawnEffect) and (cbParticleDespawnEffect.ItemIndex >= 0) then
    FOverlay.DespawnEffect := TParticleDespawnEffect(cbParticleDespawnEffect.ItemIndex)
  else if (Sender = cbParticleHoverEffect) and (cbParticleHoverEffect.ItemIndex >= 0) then
    FOverlay.HoverEffect := TParticleHoverEffect(cbParticleHoverEffect.ItemIndex)
  else if (Sender = cbParticleMorphEffect) and (cbParticleMorphEffect.ItemIndex >= 0) then
    FOverlay.MorphEffect := TParticleMorphEffect(cbParticleMorphEffect.ItemIndex)
  else if (Sender = cbParticleUIStyle) and (cbParticleUIStyle.ItemIndex >= 0) then
    FOverlay.UIStyle := TParticleUIStyle(cbParticleUIStyle.ItemIndex);
end;

procedure TForm1.Button1Click(Sender: TObject);
begin
  Memo1.Visible := not Memo1.Visible;
end;

procedure TForm1.Timer1Timer(Sender: TObject);

  procedure RegisterTree(AParent: TFmxObject);
  var
    K: Integer;
    Child: TFmxObject;
  begin
    for K := 0 to AParent.ChildrenCount - 1 do
    begin
      Child := AParent.Children[K];
      if (Child is TControl) and (Child <> FOverlay) then
      begin
        if (Child.Name <> '') then
        begin
          FOverlay.RegisterOverlayControl(TControl(Child), True);
          if (Child is TCustomMemo) or (Child is TCustomGrid) or (Child is TCustomTreeView) or (Child is TCustomListBox) or (Child is TCustomComboEdit) then
            Continue;
        end;
        RegisterTree(Child);
      end;
    end;
  end;

begin
  Timer1.Enabled := False;
  if Assigned(FOverlay) then
    Exit;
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

procedure TForm1.TrackBar1Change(Sender: TObject);
begin
  ProgressBar1.Value := TrackBar1.Value;
end;

end.

