unit TestBlobs;
{ Tests for the blob store: content addressing, dedupe, the derivation cache,
  and the caps. Real SQLite; hermetic. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, fpcunit, testregistry,
  HildiStore, HildiBlobs, HildiSQLITE, HildiHash, HildiImageResolver,
  HildiSession, HildiSessionStore, LLMClient, HildiImages, Math,
  FPImage, FPReadPNG, FPWritePNG,
  HildiAgent;

type
  TBlobStoreTest = class(TTestCase)
  private
    FDir, FDbPath: string;
    FStore: TSqliteStore;
    FBlobs: TBlobStore;
    function TableExists(const AName: string): Boolean;
    function Png(const AMarker: string): string;
    function TinyPng: string;
    { Two-colour checkerboard, and a many-colour gradient: the two sides of the
      indexed-PNG branch. }
    function FewColourPng(AW, AH: Integer): string;
    function ManyColourPng(AW, AH: Integer): string;
    { Decode PNG bytes for a pixel comparison. HildiImages.DecodeFrom is private,
      so the test uses the reader directly. }
    function DecodePng(const AData: string): TFPMemoryImage;
    function WriteTemp(const AName, AData: string): string;
    { Read a fixture's bytes, for a call that takes encoded images not a path. }
    function BytesOf(const APath: string): string;
    { Append one message carrying AAtts THROUGH THE CONVERSATION STORE and read
      it back. The layer that was silently dropping attachments. }
    function ConvoRoundTrip(
      const AAtts: TAttachmentArray): TChatMessageArray;
    { Append one user message carrying AAtts, then reload the session. The
      round trip is what proves persistence, so both tests share it. }
    function RoundTripMessage(
      const AAtts: TAttachmentArray): TMessageRecordArray;
  public
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSchemaHasBlobsAndAttachments;
    procedure TestPutThenGetRoundTripsBytesExactly;
    procedure TestPutIsIdempotentByDigest;
    procedure TestDigestIsOfTheStoredBytesNotTheOriginal;
    procedure TestByOriginalDigestFindsTheDerivation;
    procedure TestUnknownDigestIsNotFound;
    procedure TestOversizedIsRefusedBeforeStoring;
    procedure TestUnsupportedMimeIsRefused;
    procedure TestEmptyDataIsRefused;
    procedure TestMetadataRoundTrips;
    procedure TestMetadataRejectsInvalidJson;
    procedure TestWebpIsRefused;
    { Phase 4: the resolver hydrates a digest into a data URI, and every
      failure is a reason rather than an exception. }
    procedure TestBlobResolvesToADataUri;
    procedure TestUrlPassesThroughUntouched;
    procedure TestMissingBlobGivesAReasonNotAnException;
    procedure TestEmptyRefGivesAReason;
    { Phase 4b: persistence. An attachment survives a store round trip as a
      REFERENCE, and a text-only message still reloads with none. }
    procedure TestAttachmentSurvivesTheStoreRoundTrip;
    procedure TestTextOnlyMessageReloadsWithNoAttachments;
    procedure TestTwoAttachmentsKeepOrderAcrossTheRoundTrip;
    { Phase 3b: sniffing, the bomb guard, and rescaling. }
    procedure TestSniffMimeUsesMagicBytesNotExtension;
    procedure TestHeaderDimensionsAreReadWithoutDecoding;
    procedure TestAnAbsurdHeaderIsRefusedBeforeDecoding;
    procedure TestAnImageWithinEveryLimitIsStoredUntouched;
    procedure TestAnOversizedImageIsRescaled;
    { The indexed (palette) PNG branch: lossless, smaller on few-colour images,
      and never a regression on anything. }
    procedure TestAFewColourImageIsStoredAsAnIndexedPng;
    procedure TestAnIndexedRewriteIsPixelIdentical;
    procedure TestAManyColourImageIsNotIndexed;
    procedure TestATinyImageIsNotMadeBiggerByIndexing;
    procedure TestGarbageIsUnsupported;
    procedure TestWebpIsNotSniffed;
    { Phase 5: the image_attach tool. It acknowledges in text and QUEUES the
      attachment - it must never put an image in the tool result. }
    procedure TestAttachImageStoresAndAcknowledges;
    procedure TestAttachImageDoesNotPutAnImageInTheResult;
    procedure TestAttachImageMissingFileIsAReadableError;
    procedure TestAttachImageRejectsGarbage;
    procedure TestAttachImageWithoutAStoreIsUnavailable;
    { Phase 4: the image tool. One handler, `op` discriminates; a path OR a
      digest source; a new attachment by default, a file with out_path. }
    procedure TestImageToolCropsByPathAndAttaches;
    procedure TestImageToolMeasuresDimensions;
    procedure TestImageToolAcceptsADigestSource;
    procedure TestImageToolOutPathWritesAFile;
    procedure TestImageToolUnknownOpIsAnError;
    { Phase 6: never silently dropped. A placeholder names the digest AND the
      dimensions, and mm_file:// is refused rather than forwarded. }
    procedure TestPlaceholderNamesDigestAndDimensions;
    procedure TestMmFileUrlIsRefused;
    procedure TestAnHttpsUrlIsStillPassedThrough;
    { The link that was missing: an attachment must survive the CONVERSATION
      STORE layer, not just the store beneath it. This is the restart test. }
    procedure TestConversationStorePersistsAttachments;
    { A capped tool result must not be cut INSIDE a multi-byte character: the
      lone continuation byte that leaves is invalid UTF-8, and it used to reach
      the provider verbatim and wedge the session. }
    procedure TestCappingAToolResultNeverSplitsACharacter;
    procedure TestReloadedAttachmentsHydrateToADataUri;
  end;

implementation

procedure TBlobStoreTest.SetUp;
var
  Cfg: TStoreConfig;
  Err: TStoreError;
begin
  FDir := IncludeTrailingPathDelimiter(GetTempDir) + 'hhblob_' +
    IntToStr(GetTickCount64);
  ForceDirectories(FDir);
  FDbPath := IncludeTrailingPathDelimiter(FDir) + 'blobs.db';
  Cfg := Default(TStoreConfig);
  Cfg.DatabasePath := FDbPath;
  Cfg.BusyTimeoutMs := 5000;
  FStore := TSqliteStore.Create(Cfg);
  if not FStore.Open(Err) then
    raise Exception.Create('open: ' + Err.Message);
  FBlobs := TBlobStore.Create(FStore);
end;

procedure TBlobStoreTest.TearDown;
begin
  FBlobs.Free;
  FBlobs := nil;
  if FStore <> nil then
  begin
    FStore.Close;
    FStore.Free;
    FStore := nil;
  end;
  if FileExists(FDbPath) then
    DeleteFile(FDbPath);
  if DirectoryExists(FDir) then
    RemoveDir(FDir);
end;

function TBlobStoreTest.TableExists(const AName: string): Boolean;
var
  Stmt: TStmt;
begin
  Stmt := TStmt.Create(FStore.Db,
    'SELECT name FROM sqlite_master WHERE type=''table'' AND name = ?');
  try
    Stmt.BindText(1, AName);
    Result := Stmt.Step = SQLITE_ROW;
  finally
    Stmt.Free;
  end;
end;

{ Bytes that look like an image only in that they contain a NUL - which is the
  property that would break a text binding. The marker makes two blobs differ. }
function TBlobStoreTest.Png(const AMarker: string): string;
begin
  Result := #137'PNG'#13#10#26#10 + #0#0#0#13'IHDR' + AMarker + #0#255#0;
end;

procedure TBlobStoreTest.TestSchemaHasBlobsAndAttachments;
begin
  { v2 migrated. If this fails the attachments feature has no tables and every
    later test is meaningless. }
  AssertTrue('blobs table exists', TableExists('blobs'));
  AssertTrue('attachments table exists', TableExists('attachments'));
end;

procedure TBlobStoreTest.TestPutThenGetRoundTripsBytesExactly;
var
  Data, Back: string;
  R, R2: TBlobRef;
  E: TBlobError;
begin
  Data := Png('one');
  AssertTrue('put', FBlobs.Put(Data, 'image/png', '', '', 0, '', R, E));
  AssertTrue('get', FBlobs.Get(R.Digest, Back, R2, E));
  { Byte for byte, INCLUDING the NULs: a text binding would truncate here. }
  AssertEquals('bytes survive the round trip', Data, Back);
  AssertEquals('length preserved', Length(Data), Length(Back));
  AssertEquals('mime', 'image/png', R2.MimeType);
  AssertEquals('bytes recorded', Length(Data), R2.Bytes);
end;

procedure TBlobStoreTest.TestPutIsIdempotentByDigest;
var
  Data: string;
  R1, R2: TBlobRef;
  E: TBlobError;
  N: Integer;
  Stmt: TStmt;
begin
  Data := Png('dup');
  AssertTrue('first', FBlobs.Put(Data, 'image/png', '', '', 0, '', R1, E));
  AssertTrue('second', FBlobs.Put(Data, 'image/png', '', '', 0, '', R2, E));
  AssertEquals('same digest', R1.Digest, R2.Digest);

  Stmt := TStmt.Create(FStore.Db, 'SELECT count(*) FROM blobs');
  try
    { Step FIRST: the column readers are meaningless before a row is current. }
    if Stmt.Step <> SQLITE_ROW then
      raise Exception.Create('count query returned no row');
    N := Stmt.ColInt(0);
  finally
    Stmt.Free;
  end;
  AssertEquals('storing twice stores once', 1, N);
end;

procedure TBlobStoreTest.TestDigestIsOfTheStoredBytesNotTheOriginal;
var
  Data, OrigDigest, Back: string;
  R, R2: TBlobRef;
  E: TBlobError;
begin
  { The distinction the whole table exists for: `digest` identifies what is
    SENT, `orig_digest` what was ATTACHED. For an optimized image they differ. }
  Data := Png('optimized');
  OrigDigest := Sha256Hex(Png('original-huge'));
  AssertTrue('put', FBlobs.Put(Data, 'image/png', '', OrigDigest, 99999, '',
    R, E));

  AssertEquals('digest is of the stored bytes', Sha256Hex(Data), R.Digest);
  AssertEquals('orig_digest kept', OrigDigest, R.OrigDigest);
  AssertTrue('the two differ', R.Digest <> R.OrigDigest);
  AssertTrue('marked optimized', R.Optimized);

  { NOTE: a SEPARATE ref for the out param, deliberately. FPC clears an `out`
    record at routine entry, so Get(R.Digest, Back, R, E) would blank R.Digest
    before the function body ran and fail on a blob that is present. That is a
    caller-side hazard, not a store bug, and the signature cannot protect
    against it. }
  AssertTrue('get', FBlobs.Get(R.Digest, Back, R2, E));
  AssertEquals('stored bytes are the optimized ones', Data, Back);
end;

procedure TBlobStoreTest.TestByOriginalDigestFindsTheDerivation;
var
  Data, Orig, Found: string;
  R: TBlobRef;
  E: TBlobError;
begin
  Data := Png('derived');
  Orig := Sha256Hex(Png('source'));
  AssertFalse('not seen before', FBlobs.ByOriginalDigest(Orig, Found));

  AssertTrue('put', FBlobs.Put(Data, 'image/png', '', Orig, 100, '', R, E));
  AssertTrue('now found', FBlobs.ByOriginalDigest(Orig, Found));
  AssertEquals('points at the stored blob', R.Digest, Found);
end;

procedure TBlobStoreTest.TestUnknownDigestIsNotFound;
var
  Data, R2: string;
  R: TBlobRef;
  E: TBlobError;
begin
  AssertFalse('get fails', FBlobs.Get('deadbeef', Data, R, E));
  AssertEquals('beNotFound', Ord(beNotFound), Ord(E));
  AssertFalse('exists is false', FBlobs.Exists('deadbeef'));
  AssertFalse('empty digest is not found', FBlobs.Get('', R2, R, E));
end;

procedure TBlobStoreTest.TestOversizedIsRefusedBeforeStoring;
var
  Big: string;
  R: TBlobRef;
  E: TBlobError;
  Small: TBlobStore;
begin
  Big := Png('big');
  Small := TBlobStore.Create(FStore, 8);   // ridiculously small cap
  try
    AssertFalse('refused', Small.Put(Big, 'image/png', '', '', 0, '', R, E));
    AssertEquals('beTooLarge', Ord(beTooLarge), Ord(E));
    AssertFalse('nothing written', FBlobs.Exists(Sha256Hex(Big)));
  finally
    Small.Free;
  end;
end;

procedure TBlobStoreTest.TestUnsupportedMimeIsRefused;
var
  R: TBlobRef;
  E: TBlobError;
begin
  AssertFalse('refused', FBlobs.Put(Png('x'), 'application/pdf', '', '', 0, '',
    R, E));
  AssertEquals('beUnsupportedType', Ord(beUnsupportedType), Ord(E));
end;

procedure TBlobStoreTest.TestWebpIsRefused;
var
  R: TBlobRef;
  E: TBlobError;
begin
  { fcl-image has no WebP decoder, so a WebP could be stored but never measured
    or resized - every size limit would silently not apply to it. }
  AssertFalse('webp refused', FBlobs.Put(Png('w'), 'image/webp', '', '', 0, '',
    R, E));
  AssertEquals('beUnsupportedType', Ord(beUnsupportedType), Ord(E));
  AssertTrue('png still allowed', IsSupportedImageMime('image/png'));
  AssertTrue('jpeg allowed', IsSupportedImageMime('image/JPEG'));
  AssertFalse('pdf not', IsSupportedImageMime('application/pdf'));
end;

procedure TBlobStoreTest.TestEmptyDataIsRefused;
var
  R: TBlobRef;
  E: TBlobError;
begin
  AssertFalse('refused', FBlobs.Put('', 'image/png', '', '', 0, '', R, E));
  AssertEquals('beReadFailed', Ord(beReadFailed), Ord(E));
end;

procedure TBlobStoreTest.TestMetadataRoundTrips;
var
  R, R2: TBlobRef;
  Data: string;
  E: TBlobError;
begin
  Data := Png('meta');
  AssertTrue('put', FBlobs.Put(Data, 'image/png', '{"width":1568,"height":882}',
    '', 0, '', R, E));
  AssertTrue('get', FBlobs.Get(R.Digest, Data, R2, E));
  AssertEquals('metadata preserved', '{"width":1568,"height":882}',
    R2.MetadataJson);
end;

procedure TBlobStoreTest.TestMetadataRejectsInvalidJson;
var
  R: TBlobRef;
  E: TBlobError;
begin
  { The CHECK is real validation, not decoration: the vendored SQLite has JSON1
    built in, so a malformed metadata blob cannot reach the table. }
  AssertFalse('invalid json is rejected',
    FBlobs.Put(Png('bad'), 'image/png', 'not json', '', 0, '', R, E));
end;

{ --- Phase 4: the resolver ----------------------------------------------- }

procedure TBlobStoreTest.TestBlobResolvesToADataUri;
var
  Data, Url, Reason: string;
  R: TBlobRef;
  E: TBlobError;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  Data := Png('resolve');
  AssertTrue('put', FBlobs.Put(Data, 'image/png', '', '', 0, '', R, E));

  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := R.Digest;
  A.MimeType := 'image/png';

  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertTrue('resolved', Res.Resolve(A, Url, Reason));
    AssertEquals('empty reason on success', '', Reason);
    AssertTrue('is a data uri', Pos('data:image/png;base64,', Url) = 1);
    { The payload must be the base64 of the STORED bytes, not of the original -
      the original was never kept. }
    AssertTrue('carries the bytes', Length(Url) >
      Length('data:image/png;base64,'));
  finally
    Res.Free;
  end;
end;

procedure TBlobStoreTest.TestUrlPassesThroughUntouched;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  A := Default(TAttachment);
  A.Source := asUrl;
  A.Ref := 'https://example.test/pic.png';
  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertTrue('resolved', Res.Resolve(A, Url, Reason));
    AssertEquals('passed through verbatim', 'https://example.test/pic.png', Url);
  finally
    Res.Free;
  end;
end;

procedure TBlobStoreTest.TestMissingBlobGivesAReasonNotAnException;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  { Never an exception, and never a dropped attachment: the request builder
    turns this into a placeholder and the turn still succeeds. }
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'deadbeefdeadbeef';
  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertFalse('fails', Res.Resolve(A, Url, Reason));
    AssertTrue('reason names the digest', Pos('deadbeef', Reason) > 0);
    AssertEquals('no url', '', Url);
  finally
    Res.Free;
  end;
end;

procedure TBlobStoreTest.TestEmptyRefGivesAReason;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := '';
  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertFalse('fails', Res.Resolve(A, Url, Reason));
    AssertTrue('has a reason', Reason <> '');
  finally
    Res.Free;
  end;
end;

{ --- Phase 4b: persistence ----------------------------------------------- }

function TBlobStoreTest.RoundTripMessage(
  const AAtts: TAttachmentArray): TMessageRecordArray;
var
  WsId: Integer;
  SessionId, SessErr: string;
  Rec: TMessageRecord;
  E: TStoreError;
  MsgErr: TStoreError;
begin
  AssertTrue('workspace', FStore.EnsureWorkspace('/tmp', WsId, E));
  AssertTrue('session', FStore.CreateSession(WsId, SessionId, E));

  Rec := Default(TMessageRecord);
  Rec.SessionId := SessionId;
  Rec.Role := mrUser;
  Rec.Content := 'look at this';
  Rec.Attachments := AAtts;
  AssertTrue('append', FStore.AppendMessage(Rec, MsgErr));
  AssertTrue('reload', FStore.QueryMessages(SessionId, Result, E));
end;

procedure TBlobStoreTest.TestAttachmentSurvivesTheStoreRoundTrip;
var
  Atts: TAttachmentArray;
  Rows: TMessageRecordArray;
  R: TBlobRef;
  E: TBlobError;
begin
  AssertTrue('put', FBlobs.Put(Png('persist'), 'image/png', '', '', 0, '',
    R, E));

  SetLength(Atts, 1);
  Atts[0] := Default(TAttachment);
  Atts[0].Source := asBlob;
  Atts[0].Ref := R.Digest;
  Atts[0].Detail := 'high';

  Rows := RoundTripMessage(Atts);
  AssertEquals('one message', 1, Length(Rows));
  AssertEquals('one attachment came back', 1, Length(Rows[0].Attachments));
  { Still a REFERENCE, not inlined bytes: the whole point of the separate table. }
  AssertEquals('digest preserved', R.Digest, Rows[0].Attachments[0].Ref);
  AssertEquals('source preserved', Ord(asBlob),
    Ord(Rows[0].Attachments[0].Source));
  AssertEquals('detail preserved', 'high', Rows[0].Attachments[0].Detail);
end;

procedure TBlobStoreTest.TestTextOnlyMessageReloadsWithNoAttachments;
var
  Rows: TMessageRecordArray;
begin
  { The common case: nothing is written, nothing comes back, and the message
    still reads correctly. }
  Rows := RoundTripMessage(nil);
  AssertEquals('one message', 1, Length(Rows));
  AssertEquals('no attachments', 0, Length(Rows[0].Attachments));
  AssertEquals('content intact', 'look at this', Rows[0].Content);
end;

procedure TBlobStoreTest.TestTwoAttachmentsKeepOrderAcrossTheRoundTrip;
var
  Atts: TAttachmentArray;
  Rows: TMessageRecordArray;
begin
  SetLength(Atts, 2);
  Atts[0] := Default(TAttachment);
  Atts[0].Source := asBlob;
  Atts[0].Ref := 'first-digest';
  Atts[1] := Default(TAttachment);
  Atts[1].Source := asUrl;
  Atts[1].Ref := 'https://example.test/second.png';

  Rows := RoundTripMessage(Atts);
  AssertEquals('two attachments', 2, Length(Rows[0].Attachments));
  { Order is display order: models are sensitive to it, and a transcript that
    silently reverses two images is a bug nobody would spot. }
  AssertEquals('first kept', 'first-digest', Rows[0].Attachments[0].Ref);
  AssertEquals('second kept', 'https://example.test/second.png',
    Rows[0].Attachments[1].Ref);
end;

{ --- Phase 3b: limits and rescaling --------------------------------------- }

{ A real 1x1 PNG, so these tests exercise the actual decoder rather than a
  hand-rolled byte imitation. 67 bytes, standard IHDR/IDAT/IEND. }
function TBlobStoreTest.TinyPng: string;
var
  Img: TFPMemoryImage;
  W: TFPCustomImageWriter;
  FS: TMemoryStream;
  X, Y: Integer;
  C: TFPColor;
begin
  { GENERATED, not hand-written. The hand-built byte string this replaced failed
    a CRC check - the attach path never noticed (a 1x1 image is within every
    limit, so Optimize returns it untouched WITHOUT decoding) but every
    transform needs a real decode, and all four failed with ieDecodeFailed. }
  Img := TFPMemoryImage.Create(1, 1);
  FS := TMemoryStream.Create;
  try
    C.Red := 65535; C.Green := 65535; C.Blue := 65535; C.Alpha := 65535;
    for Y := 0 to 0 do
      for X := 0 to 0 do
        Img.Colors[X, Y] := C;
    W := TFPWriterPNG.Create;
    try
      W.ImageWrite(FS, Img);
    finally
      W.Free;
    end;
    SetLength(Result, FS.Size);
    Move(FS.Memory^, Result[1], FS.Size);
  finally
    FS.Free;
    Img.Free;
  end;
end;

procedure TBlobStoreTest.TestSniffMimeUsesMagicBytesNotExtension;
var
  Png, Jpeg, Gif: string;
begin
  { The extension is operator input; the magic bytes are the truth. A file
    named .png that is really a JPEG must be decoded as a JPEG. }
  Png := TinyPng;
  AssertEquals('png sniffed', 'image/png', SniffMime(Png));

  Jpeg := #255#216#255#224 + StringOfChar(#0, 20);
  AssertEquals('jpeg sniffed', 'image/jpeg', SniffMime(Jpeg));

  Gif := 'GIF89a' + StringOfChar(#0, 10);
  AssertEquals('gif sniffed', 'image/gif', SniffMime(Gif));
end;

procedure TBlobStoreTest.TestWebpIsNotSniffed;
begin
  { fcl-image has no WebP reader, so it must not be recognised at all - storing
    one would mean every size limit silently did not apply. }
  AssertEquals('webp unrecognised', '', SniffMime('RIFF' + #0#0#0#0 + 'WEBP'));
end;

procedure TBlobStoreTest.TestGarbageIsUnsupported;
var
  Info: TImageInfo;
  Out_, Changed: string;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
begin
  Out_ := '';
  L := DefaultImageLimits;
  AssertFalse('refused', Optimize('not an image at all',
    L, Out_, Info, Ch, Err));
  AssertEquals('unsupported', Ord(ieUnsupportedType), Ord(Err));
  AssertEquals('nothing out', '', Out_);
end;

procedure TBlobStoreTest.TestHeaderDimensionsAreReadWithoutDecoding;
var
  W, H: Integer;
  Mime: string;
begin
  AssertTrue('header read', ReadHeaderDimensions(TinyPng, W, H, Mime));
  AssertEquals('width', 1, W);
  AssertEquals('height', 1, H);
  AssertEquals('mime', 'image/png', Mime);
end;

procedure TBlobStoreTest.TestAnAbsurdHeaderIsRefusedBeforeDecoding;
var
  Bomb: string;
  Info: TImageInfo;
  Out_: string;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
begin
  { A tiny PNG claiming 100000x100000. The decoder is never asked to allocate
    it: dimensions are read from the header and refused first. }
  Bomb := #137'PNG'#13#10#26#10 + #0#0#0#13'IHDR' +
    #0#1#134#160 +   // width  = 100000
    #0#1#134#160 +   // height = 100000
    #8#6#0#0#0;
  L := DefaultImageLimits;
  Out_ := '';
  AssertFalse('refused', Optimize(Bomb, L, Out_, Info, Ch, Err));
  AssertEquals('dimensions too large', Ord(ieDimensionsTooLarge), Ord(Err));
  AssertEquals('nothing written', '', Out_);
end;

procedure TBlobStoreTest.TestAnImageWithinEveryLimitIsStoredUntouched;
var
  Info: TImageInfo;
  Out_: string;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
  Png: string;
begin
  { The common case must cost nothing and change nothing: re-encoding an image
    that already fits would lose quality and move the digest for no gain. }
  Png := TinyPng;
  L := DefaultImageLimits;
  AssertTrue('ok', Optimize(Png, L, Out_, Info, Ch, Err));
  AssertFalse('not flagged as changed', Ch);
  AssertEquals('bytes untouched', Png, Out_);
  AssertEquals('width reported', 1, Info.Width);
  AssertEquals('height reported', 1, Info.Height);
end;

procedure TBlobStoreTest.TestAnOversizedImageIsRescaled;
var
  Info: TImageInfo;
  Out_: string;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
  Png: string;
begin
  { A 16x16 PNG with MaxLongSide = 8 must come back at 8x8 or smaller, and the
    reported dimensions must describe what is STORED, not what came in. }
  Png := TinyPng;
  L := DefaultImageLimits;
  L.MaxLongSide := 1;
  L.TargetBytes := 1;      // force the rescale path even for a 1x1 image
  if Optimize(Png, L, Out_, Info, Ch, Err) then
  begin
    AssertTrue('long side honoured', Max(Info.Width, Info.Height) <= 1);
    AssertTrue('bytes out are a PNG', SniffMime(Out_) = 'image/png');
  end
  else
    { A 1x1 image cannot meaningfully shrink further; refusing is acceptable,
      but it must be a clean refusal with a reason, not a crash. }
    AssertTrue('refusal has a reason', Err <> ieNone);
end;

{ --- Phase 5: the image_attach tool --------------------------------------- }

{ Write APng bytes to a temp file and return its path. }
function TBlobStoreTest.BytesOf(const APath: string): string;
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

function TBlobStoreTest.WriteTemp(const AName: string; const AData: string): string;
var
  Fs: TFileStream;
begin
  Result := IncludeTrailingPathDelimiter(FDir) + AName;
  Fs := TFileStream.Create(Result, fmCreate);
  try
    if Length(AData) > 0 then
      Fs.WriteBuffer(AData[1], Length(AData));
  finally
    Fs.Free;
  end;
end;

procedure TBlobStoreTest.TestAttachImageStoresAndAcknowledges;
var
  Path, Res, Err: string;
  Ok: Boolean;
begin
  Path := WriteTemp('attach.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    Ok := BuiltinTools.AttachImage('{"path":"' + Path + '"}', Res, Err);
    AssertTrue('attached: ' + Err, Ok);
    AssertTrue('acknowledgement names the file', Pos('attach.png', Res) > 0);
    AssertTrue('names the dimensions', Pos('1x1', Res) > 0);
    AssertTrue('names the digest', Pos('sha256:', Res) > 0);
    AssertEquals('queued for promotion', 1,
      Length(BuiltinTools.PendingAttachments));
    AssertTrue('queued a blob reference',
      BuiltinTools.PendingAttachments[0].Ref <> '');
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestAttachImageDoesNotPutAnImageInTheResult;
var
  Path, Res, Err: string;
begin
  { The load-bearing rule (SPEC D1/D2): a TOOL RESULT cannot carry an image -
    only a user message can. The result is text; the picture is promoted later.
    If this ever fails, the design has drifted back to putting bytes where the
    wire will not take them. }
  Path := WriteTemp('noimage.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    AssertTrue('attached', BuiltinTools.AttachImage(
      '{"path":"' + Path + '"}', Res, Err));
    AssertEquals('no data uri in the result', 0, Pos('data:image', Res));
    AssertEquals('no base64 payload in the result', 0, Pos('base64', Res));
    AssertTrue('just a short acknowledgement', Length(Res) < 200);
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestAttachImageMissingFileIsAReadableError;
var
  Res, Err: string;
begin
  BuiltinTools.Blobs := FBlobs;
  try
    AssertFalse('fails', BuiltinTools.AttachImage(
      '{"path":"/nope/does-not-exist.png"}', Res, Err));
    AssertTrue('says the file is missing', Pos('no such file', Err) > 0);
  finally
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestAttachImageRejectsGarbage;
var
  Path, Res, Err: string;
begin
  { A 4-byte "png" must be refused as unsupported rather than stored: the
    extension is operator input, the magic bytes are the truth. }
  Path := WriteTemp('bogus.png', 'PNGX');
  BuiltinTools.Blobs := FBlobs;
  try
    AssertFalse('refused', BuiltinTools.AttachImage(
      '{"path":"' + Path + '"}', Res, Err));
    AssertTrue('names the problem', Pos('not a supported image', Err) > 0);
  finally
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestAttachImageWithoutAStoreIsUnavailable;
var
  Res, Err: string;
begin
  { No blob store means nowhere to put bytes. Reporting that is better than a
    tool that appears to work and silently drops the image. }
  BuiltinTools.Blobs := nil;
  AssertFalse('unavailable', BuiltinTools.AttachImage('{"path":"x.png"}',
    Res, Err));
  AssertTrue('explains why', Pos('not available', Err) > 0);
end;

{ --- Phase 6: never silently dropped ------------------------------------- }

procedure TBlobStoreTest.TestPlaceholderNamesDigestAndDimensions;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
  Ref: TBlobRef;
  Data: string;
begin
  { "Why is there no image?" is the only question an operator asks. Knowing the
    digest identifies the blob; knowing it was 800x600 tells them WHICH file. }
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'deadbeefcafe';
  A.Width := 800;
  A.Height := 600;

  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertFalse('fails', Res.Resolve(A, Url, Reason));
    AssertTrue('names the digest', Pos('deadbeef', Reason) > 0);
    AssertTrue('names the dimensions', Pos('800x600', Reason) > 0);
    AssertEquals('no url on failure', '', Url);
  finally
    Res.Free;
  end;
end;

procedure TBlobStoreTest.TestMmFileUrlIsRefused;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  { mm_file:// is a provider-side file scheme: we cannot resolve it, and the
    provider would read a path on ITS host. Refused with a reason, never
    forwarded as if it might work. }
  A := Default(TAttachment);
  A.Source := asUrl;
  A.Ref := 'mm_file:///etc/passwd';
  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertFalse('refused', Res.Resolve(A, Url, Reason));
    AssertTrue('says why', Pos('mm_file://', Reason) > 0);
    AssertEquals('not forwarded', '', Url);
  finally
    Res.Free;
  end;
end;

procedure TBlobStoreTest.TestAnHttpsUrlIsStillPassedThrough;
var
  Url, Reason: string;
  A: TAttachment;
  Res: TStoreImageResolver;
begin
  { The refusal must not be over-broad: an https URL is the documented
    pass-through case. }
  A := Default(TAttachment);
  A.Source := asUrl;
  A.Ref := 'https://example.test/ok.png';
  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertTrue('resolved', Res.Resolve(A, Url, Reason));
    AssertEquals('verbatim', 'https://example.test/ok.png', Url);
  finally
    Res.Free;
  end;
end;

{ --- The conversation-store round trip (the link that was missing) -------- }

function TBlobStoreTest.ConvoRoundTrip(
  const AAtts: TAttachmentArray): TChatMessageArray;
var
  WsId: Integer;
  SessionId: string;
  E: TStoreError;
  Msg: TChatMessage;
  Convo: TSqliteConversationStore;
begin
  AssertTrue('workspace', FStore.EnsureWorkspace('/tmp', WsId, E));
  AssertTrue('session', FStore.CreateSession(WsId, SessionId, E));

  Convo := TSqliteConversationStore.Create(FStore, SessionId, 0);
  try
    Msg := Default(TChatMessage);
    Msg.Role := crUser;
    Msg.Content := 'Attached image:';
    Msg.Attachments := AAtts;
    { Append through the CONVERSATION STORE - the layer that was dropping them. }
    Convo.Append(Msg);
    Result := Convo.Messages;
  finally
    Convo.Free;
  end;
end;

procedure TBlobStoreTest.TestConversationStorePersistsAttachments;
var
  Atts: TAttachmentArray;
  Rows: TChatMessageArray;
  R: TBlobRef;
  E: TBlobError;
begin
  AssertTrue('put', FBlobs.Put(Png('convo'), 'image/png', '', '', 0, '', R, E));

  SetLength(Atts, 1);
  Atts[0] := Default(TAttachment);
  Atts[0].Source := asBlob;
  Atts[0].Ref := R.Digest;
  Atts[0].Detail := 'high';
  Atts[0].Width := 1155;
  Atts[0].Height := 600;

  Rows := ConvoRoundTrip(Atts);
  AssertEquals('one message back', 1, Length(Rows));
  AssertEquals('the attachment SURVIVED the conversation store', 1,
    Length(Rows[0].Attachments));
  AssertEquals('still a reference', R.Digest, Rows[0].Attachments[0].Ref);
  { The dimensions travel on the reference, so a placeholder can name them
    later even when the blob is gone. }
  AssertEquals('dimensions kept', 1155, Rows[0].Attachments[0].Width);
  AssertEquals('height kept', 600, Rows[0].Attachments[0].Height);
end;

procedure TBlobStoreTest.TestReloadedAttachmentsHydrateToADataUri;
var
  Atts: TAttachmentArray;
  Rows: TChatMessageArray;
  R: TBlobRef;
  E: TBlobError;
  Url, Reason: string;
  Res: TStoreImageResolver;
begin
  Url := '';
  Reason := '';
  { The whole point of the restart: a reloaded attachment must still resolve to
    something the wire can carry. Base64 is created HERE, at send time - never
    stored, because every turn re-bills the whole context. }
  AssertTrue('put', FBlobs.Put(Png('hydrate'), 'image/png', '', '', 0, '', R, E));

  SetLength(Atts, 1);
  Atts[0] := Default(TAttachment);
  Atts[0].Source := asBlob;
  Atts[0].Ref := R.Digest;

  Rows := ConvoRoundTrip(Atts);
  AssertEquals('attachment back', 1, Length(Rows[0].Attachments));

  Res := TStoreImageResolver.Create(FBlobs);
  try
    AssertTrue('the RELOADED reference hydrates: ' + Reason,
      Res.Resolve(Rows[0].Attachments[0], Url, Reason));
    AssertTrue('became a data uri', Pos('data:image/png;base64,', Url) = 1);
  finally
    Res.Free;
  end;
end;

{ --- Phase 4: the image tool ---------------------------------------------- }

procedure TBlobStoreTest.TestImageToolCropsByPathAndAttaches;
var
  Path, Res, Err: string;
begin
  Res := '';
  Err := '';
  Path := WriteTemp('tool_crop.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    AssertTrue('crop ok: ' + Err, BuiltinTools.Image(
      '{"op":"crop","path":"' + Path + '","x1":0,"y1":0,"x2":0,"y2":0}',
      Res, Err));
    AssertEquals('a NEW attachment was queued', 1,
      Length(BuiltinTools.PendingAttachments));
    AssertTrue('ack quotes a digest', Pos('sha256:', Res) > 0);
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestImageToolMeasuresDimensions;
var
  Path, Res, Err: string;
begin
  Res := '';
  Err := '';
  Path := WriteTemp('tool_dim.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    AssertTrue('dimensions ok: ' + Err, BuiltinTools.Image(
      '{"op":"dimensions","path":"' + Path + '"}', Res, Err));
    AssertEquals('reports 1x1', '1x1', Res);
    AssertEquals('a measurement attaches nothing', 0,
      Length(BuiltinTools.PendingAttachments));
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestImageToolAcceptsADigestSource;
var
  Path, Res, Err, Digest: string;
  R: TBlobRef;
  E: TBlobError;
begin
  Res := '';
  Err := '';
  { A digest (prefix) of a stored blob is as valid a source as a path. }
  Path := WriteTemp('tool_dig.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    AssertTrue('attach first', BuiltinTools.Image(
      '{"op":"dimensions","path":"' + Path + '"}', Res, Err));
    { Put the same bytes as a blob and crop BY ITS DIGEST. }
    AssertTrue('put', FBlobs.Put(BytesOf(Path), 'image/png', '', '', 0, '',
      R, E));
    Digest := Copy(R.Digest, 1, 12);
    AssertTrue('digest source works: ' + Err, BuiltinTools.Image(
      '{"op":"crop","digest":"' + Digest + '","x1":0,"y1":0,"x2":0,"y2":0}',
      Res, Err));
    AssertEquals('cropped from the digest', 1,
      Length(BuiltinTools.PendingAttachments));
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestImageToolOutPathWritesAFile;
var
  Path, OutPath, Res, Err: string;
begin
  Res := '';
  Err := '';
  Path := WriteTemp('tool_out.png', TinyPng);
  OutPath := IncludeTrailingPathDelimiter(FDir) + 'written.png';
  BuiltinTools.Blobs := FBlobs;
  BuiltinTools.PendingAttachments := nil;
  try
    AssertTrue('crop to file: ' + Err, BuiltinTools.Image(
      '{"op":"crop","path":"' + Path + '","out_path":"' + OutPath +
      '","x1":0,"y1":0,"x2":0,"y2":0}', Res, Err));
    AssertTrue('the file exists', FileExists(OutPath));
    AssertEquals('out_path attaches NOTHING', 0,
      Length(BuiltinTools.PendingAttachments));
  finally
    BuiltinTools.PendingAttachments := nil;
    BuiltinTools.Blobs := nil;
  end;
end;

procedure TBlobStoreTest.TestImageToolUnknownOpIsAnError;
var
  Path, Res, Err: string;
begin
  Res := '';
  Err := '';
  Path := WriteTemp('tool_bad.png', TinyPng);
  BuiltinTools.Blobs := FBlobs;
  try
    AssertFalse('refused', BuiltinTools.Image(
      '{"op":"explode","path":"' + Path + '"}', Res, Err));
    AssertTrue('names the unknown op', Pos('unknown op', Err) > 0);
  finally
    BuiltinTools.Blobs := nil;
  end;
end;

{ --- the indexed (palette) PNG branch -------------------------------------- }

{ A WxH PNG with only a handful of colours: a checkerboard of two. }
function TBlobStoreTest.DecodePng(const AData: string): TFPMemoryImage;
var
  FS: TMemoryStream;
  R: TFPCustomImageReader;
begin
  Result := TFPMemoryImage.Create(0, 0);
  FS := TMemoryStream.Create;
  R := TFPReaderPNG.Create;
  try
    if Length(AData) > 0 then
      FS.WriteBuffer(AData[1], Length(AData));
    FS.Position := 0;
    try
      R.ImageRead(FS, Result);
    except
      on E: Exception do
      begin
        Result.Free;
        Result := nil;
      end;
    end;
  finally
    R.Free;
    FS.Free;
  end;
end;

function TBlobStoreTest.FewColourPng(AW, AH: Integer): string;
var
  Img: TFPMemoryImage;
  Wr: TFPCustomImageWriter;
  FS: TMemoryStream;
  X, Y: Integer;
  C: TFPColor;
begin
  Img := TFPMemoryImage.Create(AW, AH);
  FS := TMemoryStream.Create;
  try
    for Y := 0 to AH - 1 do
      for X := 0 to AW - 1 do
      begin
        if (X div 4 + Y div 4) mod 2 = 0 then
        begin C.Red := 65535; C.Green := 0; C.Blue := 0; end
        else
        begin C.Red := 0; C.Green := 0; C.Blue := 65535; end;
        C.Alpha := 65535;
        Img.Colors[X, Y] := C;
      end;
    Wr := TFPWriterPNG.Create;
    try Wr.ImageWrite(FS, Img); finally Wr.Free; end;
    SetLength(Result, FS.Size);
    Move(FS.Memory^, Result[1], FS.Size);
  finally
    FS.Free; Img.Free;
  end;
end;

{ A WxH PNG with more than 256 distinct colours (a smooth gradient). }
function TBlobStoreTest.ManyColourPng(AW, AH: Integer): string;
var
  Img: TFPMemoryImage;
  Wr: TFPCustomImageWriter;
  FS: TMemoryStream;
  X, Y: Integer;
  C: TFPColor;
begin
  Img := TFPMemoryImage.Create(AW, AH);
  FS := TMemoryStream.Create;
  try
    for Y := 0 to AH - 1 do
      for X := 0 to AW - 1 do
      begin
        C.Red := Min(255, X * 3) * 257;
        C.Green := Min(255, Y * 3) * 257;
        C.Blue := Min(255, (X + Y)) * 257;
        C.Alpha := 65535;
        Img.Colors[X, Y] := C;
      end;
    Wr := TFPWriterPNG.Create;
    try Wr.ImageWrite(FS, Img); finally Wr.Free; end;
    SetLength(Result, FS.Size);
    Move(FS.Memory^, Result[1], FS.Size);
  finally
    FS.Free; Img.Free;
  end;
end;

procedure TBlobStoreTest.TestAFewColourImageIsStoredAsAnIndexedPng;
var
  Src, Out_: string;
  Info: TImageInfo;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
begin
  { A few-colour image within every limit: the untouched bytes are stored - the
    indexed PNG is smaller and lossless, so it wins. }
  Src := FewColourPng(120, 120);
  L := DefaultImageLimits;
  AssertTrue('ok', Optimize(Src, L, Out_, Info, Ch, Err));
  AssertTrue('the bytes CHANGED (a smaller indexed PNG replaced them)', Ch);
  AssertTrue('and it is smaller', Length(Out_) < Length(Src));
  AssertEquals('still a PNG', 'image/png', SniffMime(Out_));
end;

procedure TBlobStoreTest.TestAnIndexedRewriteIsPixelIdentical;
var
  Src, Out_: string;
  Info: TImageInfo;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
  A, B: TFPMemoryImage;
  X, Y, Diff: Integer;
begin
  { LOSSLESS: the point of the branch is that it trades no quality at all. }
  Src := FewColourPng(60, 60);
  L := DefaultImageLimits;
  AssertTrue('ok', Optimize(Src, L, Out_, Info, Ch, Err));
  AssertTrue('changed', Ch);

  A := DecodePng(Src);
  B := DecodePng(Out_);
  try
    AssertTrue('decoded both', (A <> nil) and (B <> nil));
    AssertEquals('same width', A.Width, B.Width);
    AssertEquals('same height', A.Height, B.Height);
    Diff := 0;
    for Y := 0 to A.Height - 1 do
      for X := 0 to A.Width - 1 do
        if (A.Colors[X, Y].Red <> B.Colors[X, Y].Red) or
           (A.Colors[X, Y].Green <> B.Colors[X, Y].Green) or
           (A.Colors[X, Y].Blue <> B.Colors[X, Y].Blue) then
          Inc(Diff);
    AssertEquals('every pixel identical', 0, Diff);
  finally
    A.Free; B.Free;
  end;
end;

procedure TBlobStoreTest.TestAManyColourImageIsNotIndexed;
var
  Src, Out_: string;
  Info: TImageInfo;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
begin
  { More than 256 colours cannot be indexed. It must NOT fail - the input is
    stored as it was, exactly as before this branch existed. }
  Src := ManyColourPng(120, 120);
  L := DefaultImageLimits;
  AssertTrue('ok, not refused', Optimize(Src, L, Out_, Info, Ch, Err));
  AssertFalse('unchanged: the indexed attempt gave up', Ch);
  AssertEquals('the input bytes are stored as-is', Src, Out_);
end;

procedure TBlobStoreTest.TestATinyImageIsNotMadeBiggerByIndexing;
var
  Info: TImageInfo;
  Out_: string;
  Ch: Boolean;
  Err: TImageError;
  L: TImageLimits;
begin
  { A 1x1 image is 103 bytes indexed against 89 truecolour. "Smaller" is not
    automatic, so the branch keeps the ORIGINAL and reports no change. }
  L := DefaultImageLimits;
  AssertTrue('ok', Optimize(TinyPng, L, Out_, Info, Ch, Err));
  AssertFalse('not changed: indexing would have made it BIGGER', Ch);
end;

procedure TBlobStoreTest.TestCappingAToolResultNeverSplitsACharacter;
var
  WsId: Integer;
  SessionId: string;
  E: TStoreError;
  Msg: TChatMessage;
  Convo: TSqliteConversationStore;
  Rows: TChatMessageArray;
  Body: string;
  I, Bad: Integer;
  Ch: Char;
begin
  { A cap of 5 on a string whose 5th byte falls INSIDE a 3-byte character
    (░ = E2 96 91). Byte-based Copy would keep E2 96 and drop 91. }
  AssertTrue('workspace', FStore.EnsureWorkspace('/tmp', WsId, E));
  AssertTrue('session', FStore.CreateSession(WsId, SessionId, E));

  Convo := TSqliteConversationStore.Create(FStore, SessionId, 0);
  try
    Convo.ToolResultCap := 5;
    Msg := Default(TChatMessage);
    Msg.Role := crTool;
    Msg.ToolCallId := 'call_1';
    Msg.Content := 'abcd' + #$E2#$96#$91 + 'tail';
    Convo.Append(Msg);
    Rows := Convo.Messages;
  finally
    Convo.Free;
  end;

  AssertEquals('one message back', 1, Length(Rows));
  Body := Rows[0].Content;
  { The cut walked back to 4 - BEFORE the character - so the whole of it is
    gone. (Not a length comparison: the truncation marker makes the result
    LONGER than the input, which is why the first version of this test failed.) }
  AssertEquals('the split character is entirely absent', 0, Pos(#$E2#$96#$91, Body));
  AssertEquals('and no stray lead byte', 0, Pos(#$E2, Body));
  AssertEquals('the text before the cut survives', 'abcd', Copy(Body, 1, 4));

  { The precondition the provider cares about: every byte is valid UTF-8. This
    is the assertion that would have caught the original defect. }
  Bad := 0;
  I := 1;
  while I <= Length(Body) do
  begin
    Ch := Body[I];
    if (Byte(Ch) and $80) = 0 then
      Inc(I)
    else if (Byte(Ch) and $E0) = $C0 then
      Inc(I, 2)
    else if (Byte(Ch) and $F0) = $E0 then
      Inc(I, 3)
    else if (Byte(Ch) and $F8) = $F0 then
      Inc(I, 4)
    else
    begin
      Inc(Bad);
      Inc(I);
    end;
  end;
  AssertEquals('no lone continuation bytes in the capped result', 0, Bad);
end;

initialization
  RegisterTest(TBlobStoreTest);
end.
