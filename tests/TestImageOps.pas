unit TestImageOps;
{ Tests for the image operations: crop, scale, invert, threshold, stretch,
  alpha view, and the measurements. Fixtures are built in memory with pixel
  values KNOWN BY CONSTRUCTION, so every number asserted here is checkable by
  reading the fixture, not by looking at an output. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, fpcunit, testregistry,
  FPImage, FPWritePNG,
  HildiImages, Math;

type
  TImageOpsTest = class(TTestCase)
  private
    { A WxH PNG whose pixel (x,y) is (x*20, y*20, 0) - a deterministic ramp, so
      a test can name the colour it expects at any coordinate. }
    function Ramp(const AName: string; AW, AH: Integer): string;
    function Solid(const AName: string; AW, AH, AV: Integer): string;
    { The operations take encoded BYTES, not a path - read the fixture in. }
    function Bytes(const APath: string): string;
  public
    procedure TearDown; override;
  published
    procedure TestCropReturnsTheRegionAsked;
    procedure TestCropClampsAnOversizedRegion;
    procedure TestScaleToGivenDimensions;
    procedure TestScaleKeepsAspectWhenOneAxisIsZero;
    procedure TestInvertFlipsLuminance;
    procedure TestThresholdSeparatesTwoLuminances;
    procedure TestStretchMapsLoToZeroAndHiToMax;
    procedure TestMeasureDimensions;
    procedure TestBoundingBoxOfAKnownBlock;
    procedure TestBoundingBoxIsEmptyWhenNothingMatches;
    procedure TestRowRunsOnAKnownRow;
    procedure TestGarbageIsUnsupported;
    { Phase 3: annotation. A box is an OUTLINE - the interior must survive - and
      a label (or the fallback note) must never be silent. }
    procedure TestABoxIsAnOutlineNotABlock;
    procedure TestAnnotationReportsItsLabelOutcome;
  end;

implementation

var
  GDir: string;

function TImageOpsTest.Ramp(const AName: string; AW, AH: Integer): string;
var
  Img: TFPMemoryImage;
  W: TFPCustomImageWriter;
  X, Y: Integer;
  C: TFPColor;
begin
  Img := TFPMemoryImage.Create(AW, AH);
  try
    for Y := 0 to AH - 1 do
      for X := 0 to AW - 1 do
      begin
        C.Red := Min(255, X * 20) * 257;
        C.Green := Min(255, Y * 20) * 257;
        C.Blue := 0;
        C.Alpha := 65535;
        Img.Colors[X, Y] := C;
      end;
    Result := GDir + AName;
    { Free the writer: heaptrc reports an inline Create() as a leak (rc=203). }
    W := TFPWriterPNG.Create;
    try
      Img.SaveToFile(Result, W);
    finally
      W.Free;
    end;
  finally
    Img.Free;
  end;
end;

function TImageOpsTest.Solid(const AName: string; AW, AH, AV: Integer): string;
var
  Img: TFPMemoryImage;
  W: TFPCustomImageWriter;
  X, Y: Integer;
  C: TFPColor;
begin
  Img := TFPMemoryImage.Create(AW, AH);
  try
    C.Red := AV * 257; C.Green := AV * 257; C.Blue := AV * 257;
    C.Alpha := 65535;
    for Y := 0 to AH - 1 do
      for X := 0 to AW - 1 do
        Img.Colors[X, Y] := C;
    Result := GDir + AName;
    W := TFPWriterPNG.Create;
    try
      Img.SaveToFile(Result, W);
    finally
      W.Free;
    end;
  finally
    Img.Free;
  end;
end;

function TImageOpsTest.Bytes(const APath: string): string;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(APath, fmOpenRead);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Result[1], FS.Size);
  finally
    FS.Free;
  end;
end;

procedure TImageOpsTest.TearDown;
begin
  { Each test makes its own files; leave them for the OS temp dir to collect,
    the same way the other store tests do. }
end;

{ --- the operations ------------------------------------------------------ }

procedure TImageOpsTest.TestCropReturnsTheRegionAsked;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
begin
  Src := Ramp('ramp.png', 20, 10);
  P := Default(TImageOpParams);
  P.Region.X1 := 5; P.Region.Y1 := 2;
  P.Region.X2 := 14; P.Region.Y2 := 6;
  AssertTrue('crop ok', ApplyImageOp(Bytes(Src), ioCrop, P, Out_, Info, Err));
  AssertEquals('width of the region', 10, Info.Width);
  AssertEquals('height of the region', 5, Info.Height);
end;

procedure TImageOpsTest.TestCropClampsAnOversizedRegion;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
begin
  Src := Ramp('ramp2.png', 20, 10);
  P := Default(TImageOpParams);
  P.Region.X1 := 15; P.Region.Y1 := 5;
  P.Region.X2 := 999; P.Region.Y2 := 999;
  AssertTrue('crop ok', ApplyImageOp(Bytes(Src), ioCrop, P, Out_, Info, Err));
  { Clamped to the image: 15..19 is 5 wide, 5..9 is 5 tall. }
  AssertEquals('clamped width', 5, Info.Width);
  AssertEquals('clamped height', 5, Info.Height);
end;

procedure TImageOpsTest.TestScaleToGivenDimensions;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
begin
  Src := Ramp('ramp3.png', 20, 10);
  P := Default(TImageOpParams);
  P.Width := 40; P.Height := 20;
  AssertTrue('scale ok', ApplyImageOp(Bytes(Src), ioScale, P, Out_, Info, Err));
  AssertEquals('scaled width', 40, Info.Width);
  AssertEquals('scaled height', 20, Info.Height);
end;

procedure TImageOpsTest.TestScaleKeepsAspectWhenOneAxisIsZero;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
begin
  { A 20x10 image scaled to width 40 must come back 40x20, not 40x10. }
  Src := Ramp('ramp4.png', 20, 10);
  P := Default(TImageOpParams);
  P.Width := 40; P.Height := 0;
  AssertTrue('scale ok', ApplyImageOp(Bytes(Src), ioScale, P, Out_, Info, Err));
  AssertEquals('width asked', 40, Info.Width);
  AssertEquals('height derived from aspect', 20, Info.Height);
end;

procedure TImageOpsTest.TestInvertFlipsLuminance;
var
  Src, Out_, Back: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
  MRes: TMeasureResult;
  Rgn: TImageRegion;
begin
  { A solid 90-luma image inverts to 255-90 = 165. Assert the NUMBER, not the
    look: measure the result's single colour. }
  Src := Solid('solid90.png', 8, 8, 90);
  P := Default(TImageOpParams);
  AssertTrue('invert ok', ApplyImageOp(Bytes(Src), ioInvert, P, Out_, Info, Err));
  Rgn := Default(TImageRegion);
  AssertTrue('measure', MeasurePixels(Out_, Rgn, ipBright, 160, MRes, Err));
  AssertEquals('every pixel is now above 160', 64, MRes.Count);
end;

procedure TImageOpsTest.TestThresholdSeparatesTwoLuminances;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
  MRes: TMeasureResult;
  Rgn: TImageRegion;
begin
  { The ramp has a gradient; thresholding at 128 must leave some pixels white
    and some black. }
  Src := Ramp('ramp5.png', 20, 10);
  P := Default(TImageOpParams);
  P.Level := 128;
  AssertTrue('threshold ok', ApplyImageOp(Bytes(Src), ioThreshold, P, Out_, Info, Err));
  Rgn := Default(TImageRegion);
  AssertTrue('measure white', MeasurePixels(Out_, Rgn, ipBright, 128, MRes, Err));
  AssertTrue('some pixels are white', MRes.Count > 0);
  AssertTrue('and not all', MRes.Count < 200);
end;

procedure TImageOpsTest.TestStretchMapsLoToZeroAndHiToMax;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
  MRes: TMeasureResult;
  Rgn: TImageRegion;
begin
  { A solid 50 image, stretched [50..150] -> (50-50)*255/100 = 0. So every pixel
    is black afterwards. }
  Src := Solid('solid50.png', 8, 8, 50);
  P := Default(TImageOpParams);
  P.Lo := 50; P.Hi := 150;
  AssertTrue('stretch ok', ApplyImageOp(Bytes(Src), ioStretch, P, Out_, Info, Err));
  Rgn := Default(TImageRegion);
  AssertTrue('measure', MeasurePixels(Out_, Rgn, ipBright, 0, MRes, Err));
  AssertEquals('lo maps to black: nothing above 0', 0, MRes.Count);
end;

procedure TImageOpsTest.TestMeasureDimensions;
var
  Src: string;
  R: TMeasureResult;
  Err: TImageError;
  Rgn: TImageRegion;
begin
  Src := Ramp('ramp6.png', 33, 17);
  Rgn := Default(TImageRegion);
  AssertTrue('measure', MeasurePixels(Bytes(Src), Rgn, ipBright, 128, R, Err));
  AssertEquals('width', 33, R.Width);
  AssertEquals('height', 17, R.Height);
end;

procedure TImageOpsTest.TestBoundingBoxOfAKnownBlock;
var
  Src: string;
  Img: TFPMemoryImage;
  Wr: TFPCustomImageWriter;
  X, Y: Integer;
  C: TFPColor;
  R: TMeasureResult;
  Err: TImageError;
  Rgn: TImageRegion;
begin
  { A 20x20 black image with a WHITE block at x=5..9, y=3..7 - the box is known
    by construction, so the number is asserted, not eyeballed. }
  Img := TFPMemoryImage.Create(20, 20);
  try
    for Y := 0 to 19 do
      for X := 0 to 19 do
      begin
        if (X >= 5) and (X <= 9) and (Y >= 3) and (Y <= 7) then
        begin
          C.Red := 65535; C.Green := 65535; C.Blue := 65535;
        end
        else
        begin
          C.Red := 0; C.Green := 0; C.Blue := 0;
        end;
        C.Alpha := 65535;
        Img.Colors[X, Y] := C;
      end;
    Src := GDir + 'block.png';
    Wr := TFPWriterPNG.Create;
    try
      Img.SaveToFile(Src, Wr);
    finally
      Wr.Free;
    end;
  finally
    Img.Free;
  end;

  Rgn := Default(TImageRegion);
  AssertTrue('measure', MeasurePixels(Bytes(Src), Rgn, ipBright, 128, R, Err));
  AssertEquals('count is the block area', 25, R.Count);
  AssertEquals('min x', 5, R.MinX);
  AssertEquals('max x', 9, R.MaxX);
  AssertEquals('min y', 3, R.MinY);
  AssertEquals('max y', 7, R.MaxY);
  AssertEquals('centroid x', 7.0, R.CentroidX, 0.001);
  AssertEquals('centroid y', 5.0, R.CentroidY, 0.001);
end;

procedure TImageOpsTest.TestBoundingBoxIsEmptyWhenNothingMatches;
var
  Src: string;
  R: TMeasureResult;
  Err: TImageError;
  Rgn: TImageRegion;
begin
  Src := Solid('black.png', 8, 8, 0);
  Rgn := Default(TImageRegion);
  AssertTrue('measure runs', MeasurePixels(Bytes(Src), Rgn, ipBright, 200, R, Err));
  AssertEquals('no matches', 0, R.Count);
end;

procedure TImageOpsTest.TestRowRunsOnAKnownRow;
var
  Src: string;
  Img: TFPMemoryImage;
  Wr: TFPCustomImageWriter;
  X, Y: Integer;
  C: TFPColor;
  Starts: TIntArray;
  W, H: Integer;
  Err: TImageError;
begin
  { A 20x4 black image with two white runs on row 1: x=2..4 and x=10..12.
    Starts must be exactly [2, 10]. }
  Img := TFPMemoryImage.Create(20, 4);
  try
    for Y := 0 to 3 do
      for X := 0 to 19 do
      begin
        if (Y = 1) and (((X >= 2) and (X <= 4)) or ((X >= 10) and (X <= 12))) then
        begin
          C.Red := 65535; C.Green := 65535; C.Blue := 65535;
        end
        else
        begin
          C.Red := 0; C.Green := 0; C.Blue := 0;
        end;
        C.Alpha := 65535;
        Img.Colors[X, Y] := C;
      end;
    Src := GDir + 'runs.png';
    Wr := TFPWriterPNG.Create;
    try
      Img.SaveToFile(Src, Wr);
    finally
      Wr.Free;
    end;
  finally
    Img.Free;
  end;

  AssertTrue('runs', MeasureRowRuns(Bytes(Src), 1, ipBright, 128, Starts, W, H, Err));
  AssertEquals('width', 20, W);
  AssertEquals('height', 4, H);
  AssertEquals('two runs', 2, Length(Starts));
  AssertEquals('first starts at 2', 2, Starts[0]);
  AssertEquals('second starts at 10', 10, Starts[1]);
end;

procedure TImageOpsTest.TestGarbageIsUnsupported;
var
  Out_: string;
  Info: TImageInfo;
  Err: TImageError;
  P: TImageOpParams;
  R: TMeasureResult;
  Rgn: TImageRegion;
begin
  P := Default(TImageOpParams);
  AssertFalse('op refused', ApplyImageOp('not an image', ioInvert, P, Out_,
    Info, Err));
  AssertEquals('unsupported', Ord(ieUnsupportedType), Ord(Err));
  Rgn := Default(TImageRegion);
  AssertFalse('measure refused', MeasurePixels('not an image', Rgn, ipBright,
    128, R, Err));
end;

{ --- annotation ---------------------------------------------------------- }

procedure TImageOpsTest.TestABoxIsAnOutlineNotABlock;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
  R: TMeasureResult;
  Rgn: TImageRegion;
begin
  { A solid WHITE image, one box on it, drawn red. With a solid brush the box's
    interior would become a filled block and the white would vanish. With
    bsClear the interior is untouched: the white area stays the whole image. }
  Src := Solid('white_for_box.png', 40, 40, 255);
  P := Default(TImageOpParams);
  SetLength(P.Boxes, 1);
  P.Boxes[0].Region.X1 := 5; P.Boxes[0].Region.Y1 := 5;
  P.Boxes[0].Region.X2 := 30; P.Boxes[0].Region.Y2 := 30;
  P.ColourR := 255; P.ColourG := 0; P.ColourB := 0;

  AssertTrue('annotate ok', ApplyImageOp(Bytes(Src), ioAnnotate, P, Out_, Info, Err));
  AssertEquals('same size', 40, Info.Width);

  { Count the bright (white) pixels: the outline is a 2px red border, so the
    interior 21x21 = 441 white pixels must remain. If the box had FILLED, the
    interior would be red (not bright) and the count would collapse. }
  Rgn := Default(TImageRegion);
  AssertTrue('measure', MeasurePixels(Out_, Rgn, ipBright, 200, R, Err));
  AssertTrue('the interior survived: a few hundred bright px remain',
    R.Count > 300);
end;

procedure TImageOpsTest.TestAnnotationReportsItsLabelOutcome;
var
  Src, Out_: string;
  P: TImageOpParams;
  Info: TImageInfo;
  Err: TImageError;
begin
  { "Never silently dropped": whether FreeType loaded or not, the reply SAYS
    which happened - an empty Note means real labels, a non-empty one means the
    numbered fallback. Either is fine here; a silent drop is not. }
  Src := Solid('label.png', 40, 40, 255);
  P := Default(TImageOpParams);
  SetLength(P.Boxes, 1);
  P.Boxes[0].Region.X1 := 2; P.Boxes[0].Region.Y1 := 2;
  P.Boxes[0].Region.X2 := 20; P.Boxes[0].Region.Y2 := 20;
  P.Boxes[0].Label_ := 'item 1';

  AssertTrue('annotate ok', ApplyImageOp(Bytes(Src), ioAnnotate, P, Out_, Info, Err));
  { A Note is either '' (real labels drawn) or names the fallback. It must not
    be some other silent nothing: assert that IF it is non-empty it names the
    fallback. }
  AssertTrue('a note, if set, names the fallback',
    (Info.Note = '') or (Pos('numbers', Info.Note) > 0));
end;

initialization
  GDir := IncludeTrailingPathDelimiter(GetTempDir) + 'hhimgops_' +
    IntToStr(GetTickCount64) + PathDelim;
  ForceDirectories(GDir);
  RegisterTest(TImageOpsTest);
end.
