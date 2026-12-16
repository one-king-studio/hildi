unit HildiImageResolver;
{ The domain side of the IImageResolver seam.

  `src/llm/` knows that an attachment carries a REFERENCE and nothing else; this
  unit turns that reference into something the wire can carry. That split is what
  keeps `llm-standalone` green: the client asks for a URL and never learns that
  SQLite exists.

  Two sources:

    asBlob  a digest into the blob store -> read the bytes, base64 them into a
            data URI. This is the ONLY place base64 is ever created, and only
            for one request - a 2 MB PNG held per message would poison a session,
            because every turn re-bills the whole context.
    asUrl   an https URL, passed through untouched. The PROVIDER fetches it,
            which is worth knowing: it discloses the URL to a third party.

  Failure is never an exception. A missing blob returns False with a reason, and
  the request builder turns that into a placeholder part: a turn that says it
  could not attach an image is strictly better than a turn that fails. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  LLMClient, HildiBlobs;

type
  { Implements IImageResolver over a TBlobStore. Not thread-safe on its own;
    the blob store takes the store's lock per call. }
  TStoreImageResolver = class(TInterfacedObject, IImageResolver)
  private
    FBlobs: TBlobStore;
  public
    constructor Create(ABlobs: TBlobStore);
    { Fills AUrl with a data URI or the passthrough URL. On failure AReason says
      why, in words an operator can act on, and the request still goes. }
    function Resolve(const AAttachment: TAttachment;
      out AUrl, AReason: string): Boolean;
  end;

{ The data-URI prefix for a mime type, or '' when the type is not one we store.
  Exposed because a test should be able to pin the exact string the wire sees
  without standing up a database. }
function DataUriFor(const AMimeType: string): string;

implementation

uses
  base64;

function DataUriFor(const AMimeType: string): string;
var
  M: string;
begin
  M := LowerCase(AMimeType);
  if M = '' then
    M := 'application/octet-stream';
  Result := 'data:' + M + ';base64,';
end;

constructor TStoreImageResolver.Create(ABlobs: TBlobStore);
begin
  inherited Create;
  FBlobs := ABlobs;
end;

function TStoreImageResolver.Resolve(const AAttachment: TAttachment;
  out AUrl, AReason: string): Boolean;
var
  Data: string;
  Ref: TBlobRef;
  Err: TBlobError;
  Why: string;
begin
  AUrl := '';
  AReason := '';

  case AAttachment.Source of
    asUrl:
      begin
        { Passed through untouched. The provider resolves it, so the operator is
          choosing to disclose the URL to a third party. }
        if AAttachment.Ref = '' then
        begin
          AReason := 'empty url';
          Exit(False);
        end;
        { `mm_file://` is a Fireworks-side file scheme. We cannot resolve it and
          the provider would read a path on ITS host - so it is refused with a
          reason rather than passed through as if it might work. Silently
          forwarding it would be a broken image at best and a remote path read
          at worst. }
        if LowerCase(Copy(AAttachment.Ref, 1, 10)) = 'mm_file://' then
        begin
          AReason := 'mm_file:// is not supported; attach the file by path';
          Exit(False);
        end;
        AUrl := AAttachment.Ref;
        Result := True;
      end;

    asBlob:
      begin
        if AAttachment.Ref = '' then
        begin
          AReason := 'no blob reference';
          Exit(False);
        end;
        if FBlobs = nil then
        begin
          AReason := 'no blob store';
          Exit(False);
        end;

        if not FBlobs.Get(AAttachment.Ref, Data, Ref, Err) then
        begin
          { Name the digest AND the dimensions. "Why is there no image?" is the
            only question an operator will ask, and knowing it was a 1920x1080
            screenshot is often what tells them which file is missing. The
            dimensions come from the attachment, because the blob is unreadable -
            that is the whole point of carrying them on the reference. }
          Why := '';
          if (AAttachment.Width > 0) and (AAttachment.Height > 0) then
            Why := Format(' %dx%d', [AAttachment.Width, AAttachment.Height]);
          case Err of
            beNotFound:
              AReason := 'blob not found (sha256:' + Copy(AAttachment.Ref, 1, 12)
                + Why + ')';
            beTooLarge:
              AReason := 'blob exceeds the size cap' + Why;
            beUnsupportedType:
              AReason := 'unsupported image type' + Why;
          else
            AReason := 'blob could not be read' + Why;
          end;
          Exit(False);
        end;

        { base64 of the STORED bytes - which are the optimized ones. The original
          was never kept, so this is the whole of what the model sees. }
        AUrl := DataUriFor(Ref.MimeType) + EncodeStringBase64(AnsiString(Data));
        Result := True;
      end;
  end;
  { No `else`: TAttachmentSource has exactly two values, so the case is
    exhaustive and a third would be a compile error rather than a silent
    placeholder - which is the better failure for a new source kind. }
end;

end.
