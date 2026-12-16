unit HildiBlobs;
{ The blob store: optimized image bytes, content-addressed by their own digest.

  Two facts live on one row, and the distinction is the whole design:

    digest      sha256 of the bytes STORED here    - identity of what is sent
    orig_digest sha256 of the bytes AS ATTACHED    - identity of what came in

  For an optimized image those differ. That is why `ByOriginalDigest` exists: a
  repeat attach asks "have I derived something from these bytes before?" and
  skips the decode, while `Get` asks "give me the bytes for this digest" and
  gets exactly what was stored.

  THE ORIGINAL IS NEVER STORED. The operator has it; this table is a working
  copy sized to fit a model, and `orig_*` columns are facts about a discarded
  file - never a way to get it back. Nothing here promises byte-for-byte
  fidelity, because resizing is the point.

  `metadata` is JSON because `data` is a generic blob: images carry
  width/height, and audio would carry duration_ms/channels. A column per
  file type does not generalise. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs,
  HildiSQLITE, HildiStore, HildiHash;

type
  { A stored blob's identity and the facts a caller needs to report it. The
    bytes themselves are deliberately absent - `Get` returns those, and a caller
    that only wants to display a size should not be able to hold an image. }
  TBlobRef = record
    Digest: string;             // sha256 of the STORED bytes
    MimeType: string;
    Bytes: Integer;             // size of the stored bytes; never used to allocate
    { Type-specific facts, JSON. For an image: width 1568, height 882.
      Absent keys mean unknown; empty-object and empty-string are equivalent. }
    MetadataJson: string;
    OrigDigest: string;         // sha256 of the original, '' when never derived
    OrigBytes: Integer;         // size of the discarded original, 0 when unknown
    Optimized: Boolean;         // False when the stored bytes are the input bytes
  end;

  TBlobError = (
    beNone,
    beNotFound,                 // digest has no blob
    beReadFailed,               // file/DB I/O failure
    beTooLarge,                 // exceeds the configured cap
    beUnsupportedType           // not an image mime type
  );

  { Owned by the store's connection; not thread-safe on its own. Every method
    takes the store's Lock, because SQLite connections are not shareable across
    threads and this shares one with everything else. }
  TBlobStore = class
  private
    FStore: TSqliteStore;
    FMaxBytes: Integer;
    function Fail(out AError: TBlobError; ACode: TBlobError): Boolean;
    function RowToRef(AStmt: TStmt): TBlobRef;
    { The same lookup as Ref, but WITHOUT taking the lock. Put already holds it
      when it dedupes, and nesting two acquires would work only because FPC's
      critical section happens to be recursive - a property not worth depending
      on, and one that would deadlock the moment it changed. }
    function RefNoLock(const ADigest: string; out ARef: TBlobRef): Boolean;
  public
    { AMaxBytes is the hard ceiling on what may enter the store at all. An image
      above it is refused rather than optimized, because decoding an unbounded
      file is itself the attack - a small PNG can declare enormous dimensions. }
    constructor Create(AStore: TSqliteStore; AMaxBytes: Integer = 8 * 1024 * 1024);

    { Stores bytes and returns their ref. A duplicate digest is a no-op returning
      the same ref, so storing twice stores once.

      `AData` is stored EXACTLY as given: the caller optimizes or rejects before
      calling, and this function never rewrites content. One digest, one byte
      sequence, forever.

      `AOrigDigest` is the digest of the bytes as they arrived. Pass '' when the
      stored bytes ARE the original. }
    function Put(const AData: string; const AMimeType: string;
      const AMetadataJson: string;
      const AOrigDigest: string; AOrigBytes: Integer;
      const AOrigMetadataJson: string;
      out ARef: TBlobRef; out AError: TBlobError): Boolean;

    { Loads the bytes FOR ONE REQUEST. The caller must not retain them past the
      request: a 2 MB PNG held per message would poison a session. }
    function Get(const ADigest: string; out AData: string;
      out ARef: TBlobRef; out AError: TBlobError): Boolean;

    function Exists(const ADigest: string): Boolean;

    { The derivation cache. Given the digest of the bytes AS ATTACHED, return
      what was derived from them, if anything. False simply means "never seen";
      the caller then derives and stores as usual. This is a lookup on an indexed
      column that has to exist anyway for provenance - it is not a second table. }
    function ByOriginalDigest(const AOrigDigest: string;
      out ADigest: string): Boolean;

    { The reference alone, without touching the bytes. }
    function Ref(const ADigest: string; out ARef: TBlobRef): Boolean;

    { Resolve a digest PREFIX to a full digest. The acknowledgement quotes 12
      hex characters and that is what the model has, so a prefix must resolve -
      but an AMBIGUOUS prefix is an error naming the ambiguity, never a silent
      pick of the first match. Exact digests also resolve here. }
    function ResolveDigest(const APrefix: string;
      out ADigest, AError: string): Boolean;

    property MaxBytes: Integer read FMaxBytes;
  end;

{ Whether a mime type is one this feature accepts. PNG, JPEG and GIF: fcl-image
  ships decoders for those, so every stored blob can be measured and optimized.
  WebP is refused on purpose - fcl-image has no reader for it, so a WebP could
  be stored but never resized or dimension-checked, and every size limit would
  silently not apply to it. }
function IsSupportedImageMime(const AMimeType: string): Boolean;

implementation

const
  { The JSON default. `''` from a caller is normalised to this so a reader never
    has to treat the two as different. }
  EmptyJson = '{}';

function IsSupportedImageMime(const AMimeType: string): Boolean;
var
  M: string;
begin
  M := LowerCase(AMimeType);
  Result := (M = 'image/png') or (M = 'image/jpeg') or (M = 'image/gif');
end;

constructor TBlobStore.Create(AStore: TSqliteStore; AMaxBytes: Integer);
begin
  inherited Create;
  FStore := AStore;
  FMaxBytes := AMaxBytes;
end;

function TBlobStore.Fail(out AError: TBlobError; ACode: TBlobError): Boolean;
begin
  AError := ACode;
  Result := False;
end;

function TBlobStore.RowToRef(AStmt: TStmt): TBlobRef;
begin
  Result.Digest := AStmt.ColText(0);
  Result.MimeType := AStmt.ColText(1);
  Result.Bytes := AStmt.ColInt(2);
  Result.MetadataJson := AStmt.ColText(3);
  Result.OrigDigest := AStmt.ColText(4);
  Result.OrigBytes := AStmt.ColInt(5);
  Result.Optimized := AStmt.ColInt(6) <> 0;
  if Result.MetadataJson = '' then
    Result.MetadataJson := EmptyJson;
end;

function TBlobStore.Put(const AData: string; const AMimeType: string;
  const AMetadataJson: string;
  const AOrigDigest: string; AOrigBytes: Integer;
  const AOrigMetadataJson: string;
  out ARef: TBlobRef; out AError: TBlobError): Boolean;
var
  Digest, Meta, OrigMeta: string;
  Stmt: TStmt;
  Lock: TCriticalSection;
begin
  AError := beNone;
  ARef := Default(TBlobRef);

  { The cap is checked BEFORE the digest is computed: hashing an arbitrarily
    large buffer is work an attacker should not be able to ask for. }
  if Length(AData) > FMaxBytes then
    Exit(Fail(AError, beTooLarge));
  if not IsSupportedImageMime(AMimeType) then
    Exit(Fail(AError, beUnsupportedType));
  if AData = '' then
    Exit(Fail(AError, beReadFailed));

  Digest := Sha256Hex(AData);
  Meta := AMetadataJson;
  if Meta = '' then
    Meta := EmptyJson;
  OrigMeta := AOrigMetadataJson;
  if OrigMeta = '' then
    OrigMeta := EmptyJson;

  Lock := FStore.Lock;
  Lock.Acquire;
  try
    { Dedupe: the bytes may already be here. Storing twice stores once, and the
      caller gets the existing ref rather than an error. }
    if RefNoLock(Digest, ARef) then
      Exit(True);

    Stmt := TStmt.Create(FStore.Db,
      'INSERT INTO blobs (digest, mime, data, bytes, metadata, orig_digest, ' +
      'orig_bytes, orig_metadata, optimized, created_at) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
    try
      if not Stmt.Valid then
        Exit(Fail(AError, beReadFailed));
      Stmt.BindText(1, Digest);
      Stmt.BindText(2, LowerCase(AMimeType));
      Stmt.BindBlob(3, AData);
      Stmt.BindInt(4, Length(AData));
      Stmt.BindText(5, Meta);
      Stmt.BindText(6, AOrigDigest);
      Stmt.BindInt(7, AOrigBytes);
      Stmt.BindText(8, OrigMeta);
      { optimized = 0 means "the stored bytes are the input bytes". A caller
        that derived them passes an orig_digest; either signal is enough, but
        the flag is what a reader checks. }
      if AOrigDigest <> '' then
        Stmt.BindInt(9, 1)
      else
        Stmt.BindInt(9, 0);
      Stmt.BindInt64(10, Trunc((Now - EncodeDate(1970, 1, 1)) * MSecsPerDay));
      if Stmt.Step <> SQLITE_DONE then
        Exit(Fail(AError, beReadFailed));
    finally
      Stmt.Free;
    end;

    Result := RefNoLock(Digest, ARef);
  finally
    Lock.Release;
  end;
end;

function TBlobStore.Get(const ADigest: string; out AData: string;
  out ARef: TBlobRef; out AError: TBlobError): Boolean;
var
  Stmt: TStmt;
  Lock: TCriticalSection;
  Key: string;
begin
  AError := beNone;
  AData := '';
  { Copy the key first. `out` does NOT protect the caller from itself: a caller
    may pass a field of the same record it is filling (Get(R.Digest, ..., R)),
    and FPC may clear the whole out record at entry, so reading ADigest after
    that point yields ''. Taking the copy here is cheap and removes the trap. }
  Key := ADigest;
  ARef := Default(TBlobRef);
  if Key = '' then
    Exit(Fail(AError, beNotFound));

  Lock := FStore.Lock;
  Lock.Acquire;
  try
    Stmt := TStmt.Create(FStore.Db,
      'SELECT digest, mime, bytes, metadata, orig_digest, orig_bytes, ' +
      'optimized, data FROM blobs WHERE digest = ?');
    try
      if not Stmt.Valid then
        Exit(Fail(AError, beReadFailed));
      Stmt.BindText(1, Key);
      if Stmt.Step <> SQLITE_ROW then
        Exit(Fail(AError, beNotFound));
      ARef := RowToRef(Stmt);
      AData := Stmt.ColBlob(7);
      Result := True;
    finally
      Stmt.Free;
    end;
  finally
    Lock.Release;
  end;
end;

function TBlobStore.RefNoLock(const ADigest: string;
  out ARef: TBlobRef): Boolean;
var
  Stmt: TStmt;
var
  Key: string;
begin
  Key := ADigest;          // see Get: the out param may alias the key
  ARef := Default(TBlobRef);
  if Key = '' then
    Exit(False);
  Stmt := TStmt.Create(FStore.Db,
    'SELECT digest, mime, bytes, metadata, orig_digest, orig_bytes, ' +
    'optimized FROM blobs WHERE digest = ?');
  try
    if not Stmt.Valid then
      Exit(False);
    Stmt.BindText(1, Key);
    if Stmt.Step <> SQLITE_ROW then
      Exit(False);
    ARef := RowToRef(Stmt);
    Result := True;
  finally
    Stmt.Free;
  end;
end;

function TBlobStore.Ref(const ADigest: string; out ARef: TBlobRef): Boolean;
var
  Lock: TCriticalSection;
begin
  Lock := FStore.Lock;
  Lock.Acquire;
  try
    Result := RefNoLock(ADigest, ARef);
  finally
    Lock.Release;
  end;
end;

function TBlobStore.Exists(const ADigest: string): Boolean;
var
  R: TBlobRef;
begin
  Result := Ref(ADigest, R);
end;

{ A digest PREFIX is what the model actually has: the acknowledgement quotes 12
  hex characters. Exact digests resolve too, so a caller need not know which it
  holds.

  An ambiguous prefix is an ERROR naming the ambiguity - never a silent pick of
  the first match. Picking one of two blobs would attach an image the model did
  not ask for, and it would look like it worked. }
function TBlobStore.ResolveDigest(const APrefix: string;
  out ADigest, AError: string): Boolean;
var
  Stmt: TStmt;
  Lock: TCriticalSection;
  Matches: TStringList;
  ExactRef: TBlobRef;
begin
  ADigest := '';
  AError := '';
  if APrefix = '' then
  begin
    AError := 'empty digest';
    Exit(False);
  end;

  { An exact digest is the common case for a full hash: resolve it directly. }
  if Ref(APrefix, ExactRef) then
  begin
    ADigest := APrefix;
    Exit(True);
  end;

  Lock := FStore.Lock;
  Lock.Acquire;
  try
    Matches := TStringList.Create;
    try
      Stmt := TStmt.Create(FStore.Db,
        'SELECT digest FROM blobs WHERE digest LIKE ? LIMIT 2');
      try
        if not Stmt.Valid then
        begin
          AError := 'could not read the blob table';
          Exit(False);
        end;
        Stmt.BindText(1, LowerCase(APrefix) + '%');
        while Stmt.Step = SQLITE_ROW do
          Matches.Add(Stmt.ColText(0));
      finally
        Stmt.Free;
      end;

      if Matches.Count = 0 then
      begin
        AError := 'no blob for digest ' + APrefix;
        Exit(False);
      end;
      if Matches.Count > 1 then
      begin
        AError := 'ambiguous digest prefix "' + APrefix + '": matches ' +
          IntToStr(Matches.Count) + ' blobs - give more characters';
        Exit(False);
      end;
      ADigest := Matches[0];
      Result := True;
    finally
      Matches.Free;
    end;
  finally
    Lock.Release;
  end;
end;

function TBlobStore.ByOriginalDigest(const AOrigDigest: string;
  out ADigest: string): Boolean;
var
  Stmt: TStmt;
  Lock: TCriticalSection;
begin
  ADigest := '';
  if AOrigDigest = '' then
    Exit(False);

  Lock := FStore.Lock;
  Lock.Acquire;
  try
    { LIMIT 1 because one original can, in principle, be derived more than once
      under different policies. Any of them is a valid answer to "have I seen
      these bytes?" - the caller only needs to skip the work. }
    Stmt := TStmt.Create(FStore.Db,
      'SELECT digest FROM blobs WHERE orig_digest = ? LIMIT 1');
    try
      if not Stmt.Valid then
        Exit(False);
      Stmt.BindText(1, AOrigDigest);
      if Stmt.Step <> SQLITE_ROW then
        Exit(False);
      ADigest := Stmt.ColText(0);
      Result := ADigest <> '';
    finally
      Stmt.Free;
    end;
  finally
    Lock.Release;
  end;
end;

end.
