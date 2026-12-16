unit HildiImages;
{ Image measurement and optimization, on fcl-image.

  Separate from HildiBlobs on purpose: the store is about bytes, this unit is
  about pixels. A blob store that also decoded images would drag the codec into
  every caller that only wanted to read a size.

  THREE LIMITS, THREE BEHAVIOURS, because "size limit" conflates questions that
  need different answers:

    byte cap (8 MB)     may this enter the store at all?  -> REJECT
    max_long_side       is it worth this many tokens?     -> RESCALE
    output target (1 MB) will it fit a context window?    -> RESCALE, re-check

  Rejection is the outer boundary; rescaling happens inside it. An image that is
  merely LARGE is rescaled. An image that is ABSURD is refused, because decoding
  an arbitrarily large file is itself the attack - a 20 KB PNG can declare
  100000x100000 and make the decoder allocate 40 GB.

  That is why dimensions are read from the HEADER first, before any decode. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils;

type
  TImageError = (
    ieNone,
    ieUnsupportedType,   // not a mime this unit can decode
    ieTooLarge,          // over the byte cap
    ieDimensionsTooLarge,// header claims absurd dimensions (decompression bomb)
    ieDecodeFailed,      // malformed or truncated
    ieEncodeFailed
  );

  TImageInfo = record
    MimeType: string;
    Width, Height: Integer;
    Bytes: Integer;
    { Anything the caller must tell the operator. ioAnnotate sets it when it
      could not render real labels and fell back to numbers - a missing label
      must never be silent. }
    Note: string;
  end;

  TImageLimits = record
    MaxBytes: Integer;      // hard ceiling on what may be stored at all
    MaxLongSide: Integer;   // above this, rescale
    TargetBytes: Integer;   // above this, rescale then re-check
    { A header claiming more than this on either side is refused WITHOUT
      decoding. Generous enough for any real screenshot; small enough that a
      bomb cannot allocate. }
    MaxDimension: Integer;
  end;

{ 8 MB in, 1568 px long side, 1 MB out, 20000 px per side. }
function DefaultImageLimits: TImageLimits;

{ Identify the type from the MAGIC BYTES, never the extension: a .png that is
  really a JPEG must be treated as a JPEG, and an extension is operator input. }
function SniffMime(const AData: string): string;

{ Dimensions from the HEADER ONLY, without decoding the pixels. This is the
  bomb guard: call it first, and refuse before allocating. }
function ReadHeaderDimensions(const AData: string; out AWidth, AHeight: Integer;
  out AMimeType: string): Boolean;

{ Decode, downscale if the long side exceeds MaxLongSide, and re-encode.

  `AChanged` reports whether the returned bytes differ from the input, which is
  what the caller records as `optimized`. When nothing needs to change the input
  is returned UNTOUCHED - re-encoding an image that already fits would lose
  quality for no gain. }
function Optimize(const AData: string; const ALimits: TImageLimits;
  out AOut: string; out AInfo: TImageInfo; out AChanged: Boolean;
  out AError: TImageError): Boolean;

{ --- operations -------------------------------------------------------- }

type
  { A rectangle in pixels. X2/Y2 = 0 means "to the edge". Out-of-bounds is
    CLAMPED to the image and the caller is told. }
  TImageRegion = record
    X1, Y1, X2, Y2: Integer;
  end;

  TImageOpKind = (
    ioCrop,        // a region -> an image of that region
    ioScale,       // to Width x Height (0 = keep that axis' aspect)
    ioInvert,      // 255 - luminance
    ioThreshold,   // luminance > Level -> white, else black
    ioStretch,     // map [Lo..Hi] luminance to 0..255, clamp outside
    ioAlphaView,   // the alpha channel as greyscale
    ioAnnotate     // draw labelled boxes onto the ORIGINAL image
  );

  { One box to draw and what to call it. The counting case: one per item. }
  TImageBox = record
    Region: TImageRegion;
    Label_: string;      // '' -> the box is drawn anyway, unlabelled
  end;

  TImageBoxArray = array of TImageBox;

  TImageOpParams = record
    Region: TImageRegion;   // ioCrop
    Width, Height: Integer; // ioScale
    Level: Integer;         // ioThreshold (0..255)
    Lo, Hi: Integer;        // ioStretch (0..255)
    Boxes: TImageBoxArray;  // ioAnnotate
    { ioAnnotate outline colour, 0..255 per channel. -1 (the Default) means the
      built-in red, so an unset record still draws something visible. }
    ColourR, ColourG, ColourB: Integer;
  end;

  { Pixels matching a predicate. A CLOSED SET on purpose: "find pixels matching
    an expression" is a query language by the back door. }
  TImagePredicate = (
    ipBright,        // luminance > threshold
    ipDark,          // luminance <= threshold
    ipNotBackground  // differs from the corner pixel by more than threshold
  );

  TMeasureResult = record
    Width, Height: Integer;   // the image's size
    Count: Integer;           // matching pixels
    MinX, MinY, MaxX, MaxY: Integer;
    CentroidX, CentroidY: Double;
  end;

  TIntArray = array of Integer;

{ Apply ONE operation to encoded image bytes and return encoded bytes.

  The decode/encode pair is the one Optimize already uses, so a GIF re-encoding
  to PNG happens here too. An operation that cannot run is an error, never a
  silent no-op. }
function ApplyImageOp(const AData: string; AOp: TImageOpKind;
  const AParams: TImageOpParams; out AOut: string; out AInfo: TImageInfo;
  out AError: TImageError): Boolean;

{ Measure the pixels matching APredicate inside ARegion (X2/Y2 = 0 -> to the
  edge). Returns the bounding box, the centroid, and how many matched. }
function MeasurePixels(const AData: string; const ARegion: TImageRegion;
  APredicate: TImagePredicate; AThreshold: Integer;
  out AResult: TMeasureResult; out AError: TImageError): Boolean;

{ Horizontal runs of matching pixels on one row. Returns the START column of
  each run (so a run's length is the gap to the next start, or to the width). }
function MeasureRowRuns(const AData: string; AY: Integer;
  APredicate: TImagePredicate; AThreshold: Integer;
  out AStarts: TIntArray; out AWidth, AHeight: Integer;
  out AError: TImageError): Boolean;


implementation

uses
  FPImage, FPReadPNG, FPWritePNG, FPReadJPEG, FPWriteJPEG,
  FPReadGIF, Math, FPImgCanv, FPCanvas, FTFont;

function DefaultImageLimits: TImageLimits;
begin
  Result.MaxBytes := 8 * 1024 * 1024;
  Result.MaxLongSide := 1568;
  Result.TargetBytes := 1 * 1024 * 1024;
  { 20000 is a real 400 MP image; anything past it is not a screenshot. }
  Result.MaxDimension := 20000;
end;

function ByteAt(const AData: string; AIndex: Integer): Byte;
begin
  if (AIndex < 1) or (AIndex > Length(AData)) then
    Result := 0
  else
    Result := Byte(AData[AIndex]);
end;

function BE32(const AData: string; AIndex: Integer): Int64;
begin
  Result := (Int64(ByteAt(AData, AIndex)) shl 24) or
            (Int64(ByteAt(AData, AIndex + 1)) shl 16) or
            (Int64(ByteAt(AData, AIndex + 2)) shl 8) or
             Int64(ByteAt(AData, AIndex + 3));
end;

function LE16(const AData: string; AIndex: Integer): Integer;
begin
  Result := Integer(ByteAt(AData, AIndex)) or
            (Integer(ByteAt(AData, AIndex + 1)) shl 8);
end;

function SniffMime(const AData: string): string;
begin
  Result := '';
  if Length(AData) < 8 then
    Exit;
  { PNG: 89 50 4E 47 }
  if (ByteAt(AData, 1) = $89) and (ByteAt(AData, 2) = $50) and
     (ByteAt(AData, 3) = $4E) and (ByteAt(AData, 4) = $47) then
    Exit('image/png');
  { JPEG: FF D8 FF }
  if (ByteAt(AData, 1) = $FF) and (ByteAt(AData, 2) = $D8) and
     (ByteAt(AData, 3) = $FF) then
    Exit('image/jpeg');
  { GIF: 'GIF8' }
  if (ByteAt(AData, 1) = 71) and (ByteAt(AData, 2) = 73) and
     (ByteAt(AData, 3) = 70) and (ByteAt(AData, 4) = 56) then
    Exit('image/gif');
  { WebP is deliberately not recognised: fcl-image has no reader, so it could be
    stored but never measured or resized. Refusing is honest. }
end;

function ReadHeaderDimensions(const AData: string; out AWidth, AHeight: Integer;
  out AMimeType: string): Boolean;
var
  I, Marker, Len: Integer;
begin
  AWidth := 0;
  AHeight := 0;
  AMimeType := SniffMime(AData);
  Result := False;
  if AMimeType = '' then
    Exit;

  if AMimeType = 'image/png' then
  begin
    { signature(8) + length(4) + 'IHDR'(4) = 16, then width, height big-endian }
    if Length(AData) < 24 then
      Exit;
    AWidth := Integer(BE32(AData, 17));
    AHeight := Integer(BE32(AData, 21));
    Result := (AWidth > 0) and (AHeight > 0);
    Exit;
  end;

  if AMimeType = 'image/gif' then
  begin
    { 'GIF89a' + logical screen width/height, little-endian }
    if Length(AData) < 10 then
      Exit;
    AWidth := LE16(AData, 7);
    AHeight := LE16(AData, 9);
    Result := (AWidth > 0) and (AHeight > 0);
    Exit;
  end;

  { JPEG: walk the marker segments to the first SOFn, which carries the size.
    SOF0/SOF1/SOF2 are baseline, extended and progressive; the rest of the SOF
    family (C4 DHT, C8 JPG, CC DAC) are NOT frame headers and must be skipped. }
  if AMimeType = 'image/jpeg' then
  begin
    I := 3;
    while I + 8 < Length(AData) do
    begin
      if ByteAt(AData, I) <> $FF then
      begin
        Inc(I);
        Continue;
      end;
      Marker := ByteAt(AData, I + 1);
      { Standalone markers carry no length. }
      if (Marker = $D8) or (Marker = $D9) or
         ((Marker >= $D0) and (Marker <= $D7)) then
      begin
        Inc(I, 2);
        Continue;
      end;
      Len := LE16(AData, I + 2);
      if Len < 2 then
        Exit;
      if (Marker = $C0) or (Marker = $C1) or (Marker = $C2) then
      begin
        { length(2), precision(1), height(2), width(2) }
        AHeight := LE16(AData, I + 5);
        AWidth := LE16(AData, I + 7);
        Exit((AWidth > 0) and (AHeight > 0));
      end;
      Inc(I, 2 + Len);
    end;
    Exit;
  end;
end;

function ReaderFor(const AMimeType: string): TFPCustomImageReader;
begin
  Result := nil;
  if AMimeType = 'image/png' then
    Result := TFPReaderPNG.Create
  else if AMimeType = 'image/jpeg' then
    Result := TFPReaderJPEG.Create
  else if AMimeType = 'image/gif' then
    Result := TFPReaderGIF.Create;
end;

{ fcl-image ships a GIF READER but no GIF WRITER, so an oversized GIF cannot be
  re-encoded as a GIF. It is written as PNG instead: lossless, and it preserves
  the transparency GIF has, where JPEG would not. The stored mime follows the
  bytes that are actually stored, so nothing downstream has to guess. }
function WriteMimeFor(const AMimeType: string): string;
begin
  if AMimeType = 'image/jpeg' then
    Result := 'image/jpeg'
  else
    Result := 'image/png';
end;

function WriterFor(const AMimeType: string): TFPCustomImageWriter;
begin
  Result := nil;
  if WriteMimeFor(AMimeType) = 'image/jpeg' then
    Result := TFPWriterJPEG.Create
  else
    Result := TFPWriterPNG.Create;
end;

{ Box-average downscale.

  NOT nearest-neighbour: each destination pixel is the AREA-WEIGHTED mean of the
  source pixels it covers, which is the correct filter for shrinking and is
  markedly better on photographs and text alike.

  ponytail: a box filter, not Lanczos. fcl-image's extinterpolation offers
  better kernels but paints through a canvas this unit would have to stand up,
  and the difference is not visible at the sizes we send. Upgrade path: use
  TLanczosInterpolation if quality ever becomes a reported problem. }
procedure Downscale(ASrc: TFPMemoryImage; ANewW, ANewH: Integer;
  ADst: TFPMemoryImage);
var
  X, Y, SX, SY, SX2, SY2, N: Integer;
  R, G, B, A: Int64;
  C: TFPColor;
begin
  for Y := 0 to ANewH - 1 do
  begin
    SY := Y * ASrc.Height div ANewH;
    SY2 := (Y + 1) * ASrc.Height div ANewH;
    if SY2 <= SY then
      SY2 := SY + 1;
    for X := 0 to ANewW - 1 do
    begin
      SX := X * ASrc.Width div ANewW;
      SX2 := (X + 1) * ASrc.Width div ANewW;
      if SX2 <= SX then
        SX2 := SX + 1;
      R := 0; G := 0; B := 0; A := 0; N := 0;
      for SY := Y * ASrc.Height div ANewH to SY2 - 1 do
        for SX := X * ASrc.Width div ANewW to SX2 - 1 do
        begin
          C := ASrc.Colors[SX, SY];
          Inc(R, C.Red);
          Inc(G, C.Green);
          Inc(B, C.Blue);
          Inc(A, C.Alpha);
          Inc(N);
        end;
      if N > 0 then
      begin
        C.Red := R div N;
        C.Green := G div N;
        C.Blue := B div N;
        C.Alpha := A div N;
      end;
      ADst.Colors[X, Y] := C;
    end;
  end;
end;

function EncodeTo(const AImg: TFPMemoryImage; const AMimeType: string;
  out AOut: string): Boolean;
var
  Writer: TFPCustomImageWriter;
  FS: TMemoryStream;
begin
  Result := False;
  AOut := '';
  Writer := WriterFor(AMimeType);
  if Writer = nil then
    Exit;
  FS := TMemoryStream.Create;
  try
    try
      Writer.ImageWrite(FS, AImg);
    except
      Exit(False);
    end;
    if FS.Size <= 0 then
      Exit;
    SetLength(AOut, FS.Size);
    Move(FS.Memory^, AOut[1], FS.Size);
    Result := True;
  finally
    FS.Free;
    Writer.Free;
  end;
end;

function DecodeFrom(const AData: string; const AMimeType: string;
  out AImg: TFPMemoryImage): Boolean;
var
  Reader: TFPCustomImageReader;
  FS: TMemoryStream;
begin
  Result := False;
  AImg := nil;
  Reader := ReaderFor(AMimeType);
  if Reader = nil then
    Exit;
  FS := TMemoryStream.Create;
  try
    if Length(AData) > 0 then
      FS.WriteBuffer(AData[1], Length(AData));
    FS.Position := 0;
    AImg := TFPMemoryImage.Create(0, 0);
    try
      Reader.ImageRead(FS, AImg);
      Result := (AImg.Width > 0) and (AImg.Height > 0);
    except
      on E: Exception do
        Result := False;
    end;
    if not Result then
    begin
      AImg.Free;
      AImg := nil;
    end;
  finally
    FS.Free;
    Reader.Free;
  end;
end;

{ Try to re-encode AImg as an INDEXED (palette) PNG and keep it only if it is
  SMALLER than the truecolour bytes it was encoded to.

  This is LOSSLESS - every pixel keeps its exact colour - so it is not a quality
  trade and needs no perceptual metric. It wins on images with few distinct
  colours: a screenshot or an icon, where colour type 3 and a palette beat
  truecolour by a wide margin (the Hildi wordmark: 38,968 -> 21,852 bytes, 46
  colours, zero pixels changed).

  Returns False when it does not apply or would not help: a non-PNG mime, more
  than 256 distinct colours (the writer refuses those), a writer that raises, or
  an output no smaller than the truecolour encoding. A 1x1 image is 103 bytes
  indexed against 89 truecolour - smaller is not automatic.

  Attribution: the idea of searching for the smallest palette encoding is
  slimdeer's (MIT, github.com/heydeer/slimdeer). This is its lossless case. }
function TryIndexedPng(const AMime: string; AImg: TFPMemoryImage;
  const ATrueColour: string; out AIndexed: string): Boolean;
var
  W: TFPWriterPNG;
  FS: TMemoryStream;
  Count: Integer;
begin
  Result := False;
  AIndexed := '';
  if AMime <> 'image/png' then
    Exit;

  { UsePalette creates the palette and converts the storage to indices; Build
    then collects the distinct colours. A failure here leaves the image in an
    unknown state, which is why every caller frees it right after. }
  try
    AImg.UsePalette := True;
    AImg.Palette.Build(AImg);
    Count := AImg.Palette.Count;
  except
    Exit;
  end;

  { More than 256 colours cannot be indexed - the writer raises. }
  if Count > 256 then
    Exit;

  W := TFPWriterPNG.Create;
  FS := TMemoryStream.Create;
  try
    try
      W.Indexed := True;
      W.UseAlpha := True;          { keep transparency, as tRNS }
      W.ImageWrite(FS, AImg);
    except
      Exit;
    end;
    if FS.Size <= 0 then
      Exit;
    SetLength(AIndexed, FS.Size);
    Move(FS.Memory^, AIndexed[1], FS.Size);
  finally
    FS.Free;
    W.Free;
  end;

  { Only a win when it is actually smaller. }
  if Length(AIndexed) >= Length(ATrueColour) then
  begin
    AIndexed := '';
    Exit;
  end;
  Result := True;
end;

function Optimize(const AData: string; const ALimits: TImageLimits;
  out AOut: string; out AInfo: TImageInfo; out AChanged: Boolean;
  out AError: TImageError): Boolean;
var
  Mime: string;
  W, H, NewW, NewH: Integer;
  Src, Dst: TFPMemoryImage;
  Encoded, Indexed: string;
  LongSide: Integer;
begin
  AOut := '';
  AChanged := False;
  AError := ieNone;
  AInfo := Default(TImageInfo);

  { 1. The byte cap, before anything is parsed. }
  if Length(AData) > ALimits.MaxBytes then
    Exit(False);

  Mime := SniffMime(AData);
  if Mime = '' then
  begin
    AError := ieUnsupportedType;
    Exit(False);
  end;

  { 2. The BOMB GUARD. Dimensions come from the header, so an absurd claim is
    refused before the decoder is asked to allocate anything. }
  if not ReadHeaderDimensions(AData, W, H, Mime) then
  begin
    AError := ieDecodeFailed;
    Exit(False);
  end;
  if (W > ALimits.MaxDimension) or (H > ALimits.MaxDimension) then
  begin
    AError := ieDimensionsTooLarge;
    Exit(False);
  end;

  AInfo.MimeType := Mime;
  AInfo.Width := W;
  AInfo.Height := H;
  AInfo.Bytes := Length(AData);

  { 3. Already within every limit? Store the input UNTOUCHED - unless an
    INDEXED (palette) PNG of it is strictly smaller. That re-encode is LOSSLESS
    (every pixel keeps its exact colour), so unlike a rescale it costs no
    quality; it wins big on few-colour images - a screenshot or an icon - and
    the Hildi wordmark goes 38,968 -> 21,852 bytes with zero pixels changed.

    A decode failure here falls back to the untouched bytes: refusing an image
    we would previously have stored is a regression, not a fix. }
  LongSide := Max(W, H);
  if (LongSide <= ALimits.MaxLongSide) and
     (Length(AData) <= ALimits.TargetBytes) then
  begin
    AOut := AData;
    if DecodeFrom(AData, Mime, Src) then
    begin
      try
        if TryIndexedPng(Mime, Src, AData, Indexed) then
        begin
          AOut := Indexed;
          AChanged := True;
          AInfo.Bytes := Length(AOut);
        end;
      finally
        Src.Free;
      end;
    end;
    Exit(True);
  end;

  { 4. Decode and rescale. }
  if not DecodeFrom(AData, Mime, Src) then
  begin
    AError := ieDecodeFailed;
    Exit(False);
  end;
  try
    if LongSide > ALimits.MaxLongSide then
    begin
      NewW := Src.Width;
      NewH := Src.Height;
      if Src.Width >= Src.Height then
      begin
        NewW := ALimits.MaxLongSide;
        NewH := Max(1, Round(Src.Height * ALimits.MaxLongSide / Src.Width));
      end
      else
      begin
        NewH := ALimits.MaxLongSide;
        NewW := Max(1, Round(Src.Width * ALimits.MaxLongSide / Src.Height));
      end;
      Dst := TFPMemoryImage.Create(NewW, NewH);
      try
        Downscale(Src, NewW, NewH, Dst);
        if not EncodeTo(Dst, Mime, Encoded) then
        begin
          AError := ieEncodeFailed;
          Exit(False);
        end;
        { The downscaled image may also be few-colour now. }
        if TryIndexedPng(Mime, Dst, Encoded, Indexed) then
          Encoded := Indexed;
      finally
        Dst.Free;
      end;
    end
    else
    begin
      { Within the dimension limit but over the byte target. Re-encoding at the
        same size is not a resize; report it rather than pretend. }
      if not EncodeTo(Src, Mime, Encoded) then
      begin
        AError := ieEncodeFailed;
        Exit(False);
      end;
      if TryIndexedPng(Mime, Src, Encoded, Indexed) then
        Encoded := Indexed;
    end;
  finally
    Src.Free;
  end;

  if Encoded = '' then
  begin
    AError := ieEncodeFailed;
    Exit(False);
  end;

  AOut := Encoded;
  AChanged := Encoded <> AData;
  { The stored facts describe what is STORED, not what came in - including the
    mime, which can change on the rescale path (a GIF becomes a PNG). }
  AInfo.Bytes := Length(AOut);
  AInfo.MimeType := WriteMimeFor(Mime);
  if AChanged then
  begin
    if ReadHeaderDimensions(AOut, W, H, Mime) then
    begin
      AInfo.Width := W;
      AInfo.Height := H;
    end;
  end;
  Result := True;
end;

{ --- operations --------------------------------------------------------- }

type
  { A decoded image plus its mime, so the encode path knows what to write. }
  TLoaded = record
    Img: TFPMemoryImage;
    Mime: string;
  end;

function LoadForOp(const AData: string; out ALoaded: TLoaded;
  out AError: TImageError): Boolean;
var
  W, H: Integer;
  Mime: string;
begin
  Result := False;
  ALoaded.Img := nil;
  ALoaded.Mime := '';
  AError := ieNone;

  Mime := SniffMime(AData);
  if Mime = '' then
  begin
    AError := ieUnsupportedType;
    Exit;
  end;
  { The bomb guard first, exactly as Optimize does: never decode a header that
    claims more than the dimension cap. }
  if not ReadHeaderDimensions(AData, W, H, Mime) then
  begin
    AError := ieDecodeFailed;
    Exit;
  end;
  if (W > DefaultImageLimits.MaxDimension) or
     (H > DefaultImageLimits.MaxDimension) then
  begin
    AError := ieDimensionsTooLarge;
    Exit;
  end;
  if not DecodeFrom(AData, Mime, ALoaded.Img) then
  begin
    AError := ieDecodeFailed;
    Exit;
  end;
  ALoaded.Mime := Mime;
  Result := True;
end;

function Luma(const C: TFPColor): Integer; inline;
begin
  Result := (C.Red shr 8 + C.Green shr 8 + C.Blue shr 8) div 3;
end;

procedure ClampRegion(const ARegion: TImageRegion; AW, AH: Integer;
  out AX1, AY1, AX2, AY2: Integer);
begin
  AX1 := ARegion.X1;
  AY1 := ARegion.Y1;
  AX2 := ARegion.X2;
  AY2 := ARegion.Y2;
  if AX2 <= 0 then AX2 := AW - 1;      // 0 means "to the edge"
  if AY2 <= 0 then AY2 := AH - 1;
  if AX1 < 0 then AX1 := 0;
  if AY1 < 0 then AY1 := 0;
  if AX2 > AW - 1 then AX2 := AW - 1;
  if AY2 > AH - 1 then AY2 := AH - 1;
  if AX2 < AX1 then AX2 := AX1;
  if AY2 < AY1 then AY2 := AY1;
end;

{ --- annotation ---------------------------------------------------------- }

{ A 3x5 digit set: the fallback when FreeType cannot be loaded. Only the digits
  - a numbered box needs nothing else, and the legend lives in the text reply.
  Each row is 3 bits, most significant first. }
const
  DigitGlyphs: array[0..9, 0..4] of Byte = (
    (7, 5, 5, 5, 7),   // 0
    (2, 2, 2, 2, 2),   // 1
    (7, 1, 7, 4, 7),   // 2
    (7, 1, 7, 1, 7),   // 3
    (5, 5, 7, 1, 1),   // 4
    (7, 4, 7, 1, 7),   // 5
    (7, 4, 7, 5, 7),   // 6
    (7, 1, 1, 1, 1),   // 7
    (7, 5, 7, 5, 7),   // 8
    (7, 5, 7, 1, 7)    // 9
  );

procedure DrawDigit(AImg: TFPMemoryImage; AX, AY, ADigit, AScale: Integer;
  const AColor: TFPColor);
var
  R, Col, PX, PY, SX, SY: Integer;
begin
  if (ADigit < 0) or (ADigit > 9) then
    Exit;
  for R := 0 to 4 do
    for Col := 0 to 2 do
      if (DigitGlyphs[ADigit, R] shr (2 - Col)) and 1 = 1 then
        for SY := 0 to AScale - 1 do
          for SX := 0 to AScale - 1 do
          begin
            PX := AX + Col * AScale + SX;
            PY := AY + R * AScale + SY;
            if (PX >= 0) and (PX < AImg.Width) and (PY >= 0) and
               (PY < AImg.Height) then
              AImg.Colors[PX, PY] := AColor;
          end;
end;

{ Try to make a FreeType font. nil when the library or the font file cannot be
  loaded - the caller then falls back, and SAYS SO. }
function TryFreeTypeFont(out AFont: TFreeTypeFont): Boolean;
const
  Candidates: array[0..3] of string = (
    '/System/Library/Fonts/Supplemental/Arial.ttf',
    '/System/Library/Fonts/Helvetica.ttc',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    '/usr/share/fonts/TTF/DejaVuSans.ttf'
  );
var
  I: Integer;
begin
  Result := False;
  AFont := nil;
  for I := 0 to High(Candidates) do
  begin
    if not FileExists(Candidates[I]) then
      Continue;
    try
      AFont := TFreeTypeFont.Create;
      AFont.Name := Candidates[I];
      AFont.Size := 16;
      Result := True;
      Exit;
    except
      on E: Exception do
      begin
        FreeAndNil(AFont);
        { The library did not load, or the font file is unreadable. Either way
          this is the fallback path - keep looking, then give up quietly. }
      end;
    end;
  end;
end;

{ Draw the boxes onto AImg. An OUTLINE, always: Brush.Style := bsClear. With a
  solid brush the interior fills - a red box became a black block that hid the
  item it pointed at. }
procedure DrawBoxes(AImg: TFPMemoryImage; const AParams: TImageOpParams;
  out ANote: string);
var
  Canvas: TFPImageCanvas;
  Font: TFreeTypeFont;
  HasFont: Boolean;
  I, X1, Y1, X2, Y2, R, G, B: Integer;
  Col, Ink: TFPColor;
begin
  ANote := '';
  R := AParams.ColourR; G := AParams.ColourG; B := AParams.ColourB;
  if (R < 0) or (G < 0) or (B < 0) then      // the Default record: red
  begin
    R := 255; G := 0; B := 0;
  end;
  Col.Red := R * 257; Col.Green := G * 257; Col.Blue := B * 257;
  Col.Alpha := 65535;

  HasFont := TryFreeTypeFont(Font);
  Canvas := TFPImageCanvas.Create(AImg);
  try
    Canvas.Brush.Style := bsClear;           // OUTLINE, never a filled block
    Canvas.Pen.FPColor := Col;
    Canvas.Pen.Width := 2;

    for I := 0 to High(AParams.Boxes) do
    begin
      ClampRegion(AParams.Boxes[I].Region, AImg.Width, AImg.Height,
        X1, Y1, X2, Y2);
      Canvas.Rectangle(X1, Y1, X2, Y2);

      if HasFont and (AParams.Boxes[I].Label_ <> '') then
      begin
        try
          Font.FPColor := Col;
          Canvas.Font := Font;
          Canvas.TextOut(X1 + 2, Y1 + 2, AParams.Boxes[I].Label_);
        except
          on E: Exception do
          begin
            { A font that loaded but cannot draw: degrade and report. }
            HasFont := False;
            ANote := 'labels rendered as numbers (FreeType unavailable)';
          end;
        end;
      end
      else if not HasFont then
        DrawDigit(AImg, X1 + 2, Y1 + 2, (I + 1) mod 10, 3, Col);
    end;

    if not HasFont and (Length(AParams.Boxes) > 0) then
      ANote := 'labels rendered as numbers (FreeType unavailable)';
  finally
    Canvas.Free;
    Font.Free;
  end;
end;


function ApplyImageOp(const AData: string; AOp: TImageOpKind;
  const AParams: TImageOpParams; out AOut: string; out AInfo: TImageInfo;
  out AError: TImageError): Boolean;
var
  L: TLoaded;
  Dst: TFPMemoryImage;
  X, Y, X1, Y1, X2, Y2, NW, NH, V, Lo, Hi, Lv: Integer;
  C: TFPColor;
  OutMime, Note: string;
begin
  AOut := '';
  AError := ieNone;
  AInfo := Default(TImageInfo);
  if not LoadForOp(AData, L, AError) then
    Exit(False);
  try
    Dst := nil;
    try
      case AOp of
        ioCrop:
          begin
            ClampRegion(AParams.Region, L.Img.Width, L.Img.Height,
              X1, Y1, X2, Y2);
            NW := X2 - X1 + 1;
            NH := Y2 - Y1 + 1;
            Dst := TFPMemoryImage.Create(NW, NH);
            for Y := 0 to NH - 1 do
              for X := 0 to NW - 1 do
                Dst.Colors[X, Y] := L.Img.Colors[X + X1, Y + Y1];
          end;

        ioScale:
          begin
            { 0 on an axis means "derive it to keep the aspect". }
            NW := AParams.Width;
            NH := AParams.Height;
            if (NW <= 0) and (NH <= 0) then
            begin
              AError := ieDecodeFailed;
              Exit(False);
            end;
            if NW <= 0 then
              NW := Max(1, Round(L.Img.Width * NH / L.Img.Height));
            if NH <= 0 then
              NH := Max(1, Round(L.Img.Height * NW / L.Img.Width));
            { The same cap as the bomb guard: an unbounded scale-up is a denial of
              service against ourselves.}
            if (NW > DefaultImageLimits.MaxDimension) or
               (NH > DefaultImageLimits.MaxDimension) then
            begin
              AError := ieDimensionsTooLarge;
              Exit(False);
            end;
            Dst := TFPMemoryImage.Create(NW, NH);
            Downscale(L.Img, NW, NH, Dst);
          end;

        ioInvert:
          begin
            Dst := TFPMemoryImage.Create(L.Img.Width, L.Img.Height);
            for Y := 0 to L.Img.Height - 1 do
              for X := 0 to L.Img.Width - 1 do
              begin
                C := L.Img.Colors[X, Y];
                C.Red := (255 - (C.Red shr 8)) * 257;
                C.Green := (255 - (C.Green shr 8)) * 257;
                C.Blue := (255 - (C.Blue shr 8)) * 257;
                Dst.Colors[X, Y] := C;
              end;
          end;

        ioThreshold:
          begin
            Lv := AParams.Level;
            if (Lv < 0) or (Lv > 255) then
            begin
              AError := ieDecodeFailed;
              Exit(False);
            end;
            Dst := TFPMemoryImage.Create(L.Img.Width, L.Img.Height);
            for Y := 0 to L.Img.Height - 1 do
              for X := 0 to L.Img.Width - 1 do
              begin
                if Luma(L.Img.Colors[X, Y]) > Lv then V := 255 else V := 0;
                C.Red := V * 257; C.Green := V * 257; C.Blue := V * 257;
                C.Alpha := 65535;
                Dst.Colors[X, Y] := C;
              end;
          end;

        ioStretch:
          begin
            Lo := AParams.Lo; Hi := AParams.Hi;
            if (Hi <= Lo) or (Lo < 0) or (Hi > 255) then
            begin
              AError := ieDecodeFailed;
              Exit(False);
            end;
            Dst := TFPMemoryImage.Create(L.Img.Width, L.Img.Height);
            for Y := 0 to L.Img.Height - 1 do
              for X := 0 to L.Img.Width - 1 do
              begin
                V := Luma(L.Img.Colors[X, Y]);
                if V < Lo then V := Lo;
                if V > Hi then V := Hi;
                V := (V - Lo) * 255 div (Hi - Lo);
                C.Red := V * 257; C.Green := V * 257; C.Blue := V * 257;
                C.Alpha := 65535;
                Dst.Colors[X, Y] := C;
              end;
          end;

        ioAlphaView:
          begin
            Dst := TFPMemoryImage.Create(L.Img.Width, L.Img.Height);
            for Y := 0 to L.Img.Height - 1 do
              for X := 0 to L.Img.Width - 1 do
              begin
                V := L.Img.Colors[X, Y].Alpha shr 8;
                C.Red := V * 257; C.Green := V * 257; C.Blue := V * 257;
                C.Alpha := 65535;
                Dst.Colors[X, Y] := C;
              end;
          end;

        ioAnnotate:
          begin
            { Draw ON THE ORIGINAL: copy it, then draw. The annotation is not a
              new picture, it is the operator's own picture with boxes on it. }
            Dst := TFPMemoryImage.Create(L.Img.Width, L.Img.Height);
            Dst.Assign(L.Img);
            DrawBoxes(Dst, AParams, Note);
          end;
      end;

      OutMime := WriteMimeFor(L.Mime);
      if not EncodeTo(Dst, L.Mime, AOut) then
      begin
        AError := ieEncodeFailed;
        Exit(False);
      end;
      AInfo.MimeType := OutMime;
      AInfo.Width := Dst.Width;
      AInfo.Height := Dst.Height;
      AInfo.Bytes := Length(AOut);
      { Report a degraded label: a box whose label vanished silently is the
        "never silently dropped" rule broken again. }
      AInfo.Note := Note;
      Result := True;
    finally
      Dst.Free;
    end;
  finally
    L.Img.Free;
  end;
end;

function Matches(const C: TFPColor; APredicate: TImagePredicate;
  AThreshold: Integer; ACorner: TFPColor): Boolean; inline;
var
  L, Lc: Integer;
begin
  L := Luma(C);
  case APredicate of
    ipBright: Result := L > AThreshold;
    ipDark:   Result := L <= AThreshold;
  else
    begin
      Lc := Luma(ACorner);
      Result := Abs(L - Lc) > AThreshold;
    end;
  end;
end;

function MeasurePixels(const AData: string; const ARegion: TImageRegion;
  APredicate: TImagePredicate; AThreshold: Integer;
  out AResult: TMeasureResult; out AError: TImageError): Boolean;
var
  L: TLoaded;
  X, Y, X1, Y1, X2, Y2: Integer;
  SumX, SumY: Int64;
  Corner: TFPColor;
begin
  AResult := Default(TMeasureResult);
  AError := ieNone;
  if not LoadForOp(AData, L, AError) then
    Exit(False);
  try
    AResult.Width := L.Img.Width;
    AResult.Height := L.Img.Height;
    ClampRegion(ARegion, L.Img.Width, L.Img.Height, X1, Y1, X2, Y2);
    Corner := L.Img.Colors[0, 0];
    AResult.MinX := MaxInt; AResult.MinY := MaxInt;
    AResult.MaxX := -1;     AResult.MaxY := -1;
    SumX := 0; SumY := 0;
    for Y := Y1 to Y2 do
      for X := X1 to X2 do
        if Matches(L.Img.Colors[X, Y], APredicate, AThreshold, Corner) then
        begin
          Inc(AResult.Count);
          Inc(SumX, X); Inc(SumY, Y);
          if X < AResult.MinX then AResult.MinX := X;
          if X > AResult.MaxX then AResult.MaxX := X;
          if Y < AResult.MinY then AResult.MinY := Y;
          if Y > AResult.MaxY then AResult.MaxY := Y;
        end;
    if AResult.Count > 0 then
    begin
      AResult.CentroidX := SumX / AResult.Count;
      AResult.CentroidY := SumY / AResult.Count;
    end
    else
    begin
      AResult.MinX := 0; AResult.MinY := 0;
    end;
    Result := True;
  finally
    L.Img.Free;
  end;
end;

function MeasureRowRuns(const AData: string; AY: Integer;
  APredicate: TImagePredicate; AThreshold: Integer;
  out AStarts: TIntArray; out AWidth, AHeight: Integer;
  out AError: TImageError): Boolean;
var
  L: TLoaded;
  X, N: Integer;
  InRun: Boolean;
  Corner: TFPColor;
begin
  AStarts := nil;
  AWidth := 0; AHeight := 0;
  AError := ieNone;
  if not LoadForOp(AData, L, AError) then
    Exit(False);
  try
    AWidth := L.Img.Width;
    AHeight := L.Img.Height;
    if (AY < 0) or (AY >= L.Img.Height) then
    begin
      AError := ieDecodeFailed;
      Exit(False);
    end;
    Corner := L.Img.Colors[0, 0];
    N := 0; InRun := False;
    for X := 0 to L.Img.Width - 1 do
    begin
      if Matches(L.Img.Colors[X, AY], APredicate, AThreshold, Corner) then
      begin
        if not InRun then
        begin
          SetLength(AStarts, N + 1);
          AStarts[N] := X;
          Inc(N);
          InRun := True;
        end;
      end
      else
        InRun := False;
    end;
    Result := True;
  finally
    L.Img.Free;
  end;
end;

end.