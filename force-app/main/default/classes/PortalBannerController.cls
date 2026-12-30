// The banner across the top of the Partner Portal home page. There is one for the whole portal, not one per project,
// so it is held as a plain Salesforce File with nothing looked up to it: the newest picture whose name carries the
// word Banner is the one the portal shows. Uploaded from the Upload Banner card on the Salesforce home page.
//
// The card checks the picture before it sends it, but every rule is checked again here: the dimensions are read from
// the file's own header, so a picture that never went through the card is held to the same rules.
public with sharing class PortalBannerController {

    // Every banner is saved with this word at the end of its name, and that is what marks it out as the banner
    @TestVisible private static final String BANNER_WORD = 'Banner';
    private static final Set<String> PICTURE_TYPES = new Set<String>{ 'PNG', 'JPG', 'JPEG' };

    // The portal's banner runs the width of the page and stands 320px tall, so the picture is asked for at twice
    // that for a sharp screen, and anything between these bounds is accepted and cropped to fit.
    @TestVisible private static final Integer IDEAL_WIDTH  = 2400;
    @TestVisible private static final Integer IDEAL_HEIGHT = 640;
    @TestVisible private static final Integer MIN_WIDTH    = 1600;
    @TestVisible private static final Integer MIN_HEIGHT   = 400;
    @TestVisible private static final Integer MAX_WIDTH    = 5000;
    @TestVisible private static final Integer MAX_HEIGHT   = 1600;
    // The banner is 3.75 wide for every 1 tall; further off than this and too much is lost to the crop
    @TestVisible private static final Decimal MIN_RATIO    = 3.00;
    @TestVisible private static final Decimal MAX_RATIO    = 4.60;
    @TestVisible private static Integer maxBytes = 2 * 1024 * 1024;
    @TestVisible private static Integer maxInlineBytes = 2 * 1024 * 1024;

    @TestVisible private static final String NO_FILE       = 'Choose a PNG or JPG picture to upload.';
    @TestVisible private static final String WRONG_TYPE    = 'The banner must be a PNG, JPG or JPEG picture.';
    @TestVisible private static final String TOO_BIG       = 'The banner must be 2 MB or smaller.';
    @TestVisible private static final String NOT_A_PICTURE = 'That file is not a readable PNG or JPG picture.';
    @TestVisible private static final String NOT_SAVED     = 'The banner could not be saved. Please try again.';
    @TestVisible private static final String NO_ACCESS     = 'You do not have permission to change the portal banner.';

    private static final Map<String, String> MIME_TYPES = new Map<String, String>{
        'PNG' => 'image/png', 'JPG' => 'image/jpeg', 'JPEG' => 'image/jpeg'
    };

    // What the card needs: the rules to show and check against, and the banner the portal is showing now
    public class BannerView {
        @AuraEnabled public Integer idealWidth  = IDEAL_WIDTH;
        @AuraEnabled public Integer idealHeight = IDEAL_HEIGHT;
        @AuraEnabled public Integer minWidth    = MIN_WIDTH;
        @AuraEnabled public Integer minHeight   = MIN_HEIGHT;
        @AuraEnabled public Integer maxWidth    = MAX_WIDTH;
        @AuraEnabled public Integer maxHeight   = MAX_HEIGHT;
        @AuraEnabled public Decimal minRatio    = MIN_RATIO;
        @AuraEnabled public Decimal maxRatio    = MAX_RATIO;
        @AuraEnabled public Integer maxBytes    = PortalBannerController.maxBytes;
        @AuraEnabled public String bannerUrl    { get; set; }
        @AuraEnabled public String fileName     { get; set; }
        @AuraEnabled public Datetime uploadedOn { get; set; }
    }

    /** The rules, and whatever banner the portal is showing now. */
    @AuraEnabled(cacheable=true)
    public static BannerView getBanner() {
        BannerView view = new BannerView();
        ContentVersion banner = bannerVersion();
        if (banner != null) {
            view.fileName = String.isNotBlank(banner.PathOnClient) ? banner.PathOnClient : banner.Title;
            view.uploadedOn = banner.CreatedDate;
            view.bannerUrl = '/sfc/servlet.shepherd/version/download/' + banner.Id;
        }
        return view;
    }

    /**
     * Saves the picture as the portal's banner.
     * fileName is used for its extension and is kept, with the word Banner on the end, as the file's name.
     */
    @AuraEnabled
    public static BannerView saveBanner(String fileName, String picture) {
        if (String.isBlank(picture) || String.isBlank(fileName)) {
            throw userError(NO_FILE);
        }
        if (!maySetTheBanner()) {
            throw userError(NO_ACCESS);
        }
        String extension = extensionOf(fileName);
        if (!PICTURE_TYPES.contains(extension.toUpperCase())) {
            throw userError(WRONG_TYPE);
        }
        // The most Base64 text a picture of maxBytes takes, checked before anything is decoded
        if (picture.length() > ((maxBytes + 2) / 3) * 4) {
            throw userError(TOO_BIG);
        }

        Blob bytes;
        try {
            bytes = EncodingUtil.base64Decode(picture);
        } catch (Exception e) {
            throw userError(NOT_A_PICTURE);
        }
        if (bytes == null || bytes.size() == 0) {
            throw userError(NO_FILE);
        }
        if (bytes.size() > maxBytes) {
            throw userError(TOO_BIG);
        }

        // Read the size out of the file's own header rather than trust what the card measured
        Size size = sizeOf(picture);
        if (size == null) {
            throw userError(NOT_A_PICTURE);
        }
        String complaint = complaintAbout(size);
        if (complaint != null) {
            throw userError(complaint);
        }

        String pathOnClient = bannerNameFor(fileName, extension.toLowerCase());
        try {
            ContentVersion banner = bannerVersion();
            if (banner != null) {
                // A new version of the banner already there, so the portal never has two to choose between
                insert as system new ContentVersion(
                    ContentDocumentId = banner.ContentDocumentId,
                    Title = withoutExtension(pathOnClient),
                    PathOnClient = pathOnClient,
                    VersionData = bytes,
                    ReasonForChange = 'New portal banner'
                );
            } else {
                // No FirstPublishLocationId: the banner is a file of its own, hung off no record
                insert as system new ContentVersion(
                    Title = withoutExtension(pathOnClient),
                    PathOnClient = pathOnClient,
                    VersionData = bytes
                );
            }
        } catch (DmlException e) {
            System.debug(LoggingLevel.ERROR, 'Portal banner not saved: ' + e.getDmlType(0) + ' ' + e.getMessage());
            throw userError(NOT_SAVED);
        }
        bytes = null;
        return getBanner();
    }

    /** Takes the banner off the portal. The file goes to the Recycle Bin. */
    @AuraEnabled
    public static BannerView removeBanner() {
        if (!maySetTheBanner()) {
            throw userError(NO_ACCESS);
        }
        try {
            ContentVersion banner = bannerVersion();
            if (banner != null) {
                delete as system [SELECT Id FROM ContentDocument WHERE Id = :banner.ContentDocumentId WITH SYSTEM_MODE];
            }
        } catch (DmlException e) {
            throw userError(NOT_SAVED);
        }
        return getBanner();
    }

    // How far back to look for a banner among the pictures named for one, before giving up
    private static final Integer CANDIDATES = 50;

    /**
     * The portal's banner: the newest picture, among the files that hang off no record, whose name carries the word
     * Banner.
     *
     * A file attached to a record is passed over, which keeps a project's own photos and brochures out of it however
     * they are named. That cannot be asked of the query - a file saved to nothing still gets its owner's personal
     * library as its first publish location, and links cannot be joined on here - so the newest candidates are read
     * and the ones hanging off a record are dropped.
     */
    @TestVisible
    private static ContentVersion bannerVersion() {
        String wanted = '%' + BANNER_WORD + '%';
        List<ContentVersion> candidates = [
            SELECT Id, Title, PathOnClient, FileType, ContentSize, ContentDocumentId, CreatedDate
            FROM ContentVersion
            WHERE IsLatest = true
                AND FileType IN :PICTURE_TYPES
                AND (Title LIKE :wanted OR PathOnClient LIKE :wanted)
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
            LIMIT :CANDIDATES
        ];
        if (candidates.isEmpty()) {
            return null;
        }
        Set<Id> documentIds = new Set<Id>();
        for (ContentVersion candidate : candidates) {
            documentIds.add(candidate.ContentDocumentId);
        }
        // A link to a user is the file's own owner; a link to anything else means it belongs to a record
        Set<Id> onARecord = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId, LinkedEntityId FROM ContentDocumentLink
            WHERE ContentDocumentId IN :documentIds WITH SYSTEM_MODE
        ]) {
            if (link.LinkedEntityId.getSObjectType() != User.SObjectType) {
                onARecord.add(link.ContentDocumentId);
            }
        }
        for (ContentVersion candidate : candidates) {
            if (!onARecord.contains(candidate.ContentDocumentId)) {
                return candidate;
            }
        }
        return null;
    }

    /**
     * The banner as a data: URL the portal can show, or null when there is none or it is too large to send inline.
     * The picture is sent with the page rather than linked, because a file linked by its address opens only for
     * somebody the file is shared with, and a portal visitor is not.
     */
    public static String bannerUrlForPortal() {
        try {
            ContentVersion banner = bannerVersion();
            if (banner == null || banner.ContentSize == null || banner.ContentSize > maxInlineBytes) {
                return null;
            }
            String mimeType = MIME_TYPES.get(banner.FileType == null ? '' : banner.FileType.trim().toUpperCase());
            if (mimeType == null) {
                return null;
            }
            // The bytes are let go before the URL is put together, which keeps the heap to about twice the picture
            Blob bytes = [SELECT VersionData FROM ContentVersion WHERE Id = :banner.Id WITH SYSTEM_MODE LIMIT 1].VersionData;
            String encoded = EncodingUtil.base64Encode(bytes);
            bytes = null;
            return 'data:' + mimeType + ';base64,' + encoded;
        } catch (Exception e) {
            // The home page shows its plain navy banner rather than fail
            System.debug(LoggingLevel.ERROR, 'Portal banner not read: ' + e.getTypeName() + ' ' + e.getMessage());
            return null;
        }
    }

    // The banner belongs to the whole portal, so only a Salesforce user sets it, never a portal login
    @TestVisible
    private static Boolean maySetTheBanner() {
        return UserInfo.getUserType() == 'Standard';
    }

    // =========================================================
    // THE RULES
    // =========================================================
    public class Size {
        public Integer width;
        public Integer height;
        private Size(Integer width, Integer height) {
            this.width = width;
            this.height = height;
        }
    }

    // What is wrong with a picture of this size, in the words the card shows, or null when nothing is
    @TestVisible
    private static String complaintAbout(Size size) {
        if (size.width < MIN_WIDTH || size.height < MIN_HEIGHT) {
            return 'That picture is too small (' + size.width + ' x ' + size.height + '). The banner must be at least '
                + MIN_WIDTH + ' x ' + MIN_HEIGHT + ' pixels; ' + IDEAL_WIDTH + ' x ' + IDEAL_HEIGHT + ' is best.';
        }
        if (size.width > MAX_WIDTH || size.height > MAX_HEIGHT) {
            return 'That picture is too large (' + size.width + ' x ' + size.height + '). The banner must be no more than '
                + MAX_WIDTH + ' x ' + MAX_HEIGHT + ' pixels; ' + IDEAL_WIDTH + ' x ' + IDEAL_HEIGHT + ' is best.';
        }
        Decimal ratio = ((Decimal) size.width).divide(size.height, 4);
        if (ratio < MIN_RATIO || ratio > MAX_RATIO) {
            return 'That picture is the wrong shape (' + size.width + ' x ' + size.height + '). The banner is a wide, short'
                + ' strip, so use a picture about ' + IDEAL_WIDTH + ' x ' + IDEAL_HEIGHT + ' pixels.';
        }
        return null;
    }

    /**
     * The width and height out of the picture's own header, or null when it is neither a PNG nor a JPEG.
     *
     * Only the front of the file is decoded: a PNG carries its size 16 bytes in, and a JPEG in the first frame header,
     * which sits behind whatever thumbnail and camera data the file begins with. Reading the whole file as hex would
     * cost several times its size in heap, so at most the first 48 KB is read - far past where either size can be.
     */
    @TestVisible
    private static Size sizeOf(String base64) {
        Integer headLength = Math.min(base64.length() - Math.mod(base64.length(), 4), 65536);
        String hex;
        try {
            hex = EncodingUtil.convertToHex(EncodingUtil.base64Decode(base64.substring(0, headLength))).toLowerCase();
        } catch (Exception e) {
            return null;
        }
        if (hex.startsWith('89504e470d0a1a0a')) {
            // PNG: the IHDR chunk's width and height are 4 bytes each, 16 bytes into the file
            return hex.length() < 48 ? null : new Size(intAt(hex, 16, 4), intAt(hex, 20, 4));
        }
        if (hex.startsWith('ffd8')) {
            return jpegSize(hex);
        }
        return null;
    }

    // Walks a JPEG's segments to its frame header, which carries the height and then the width
    private static Size jpegSize(String hex) {
        Integer at = 2;
        Integer bytes = hex.length() / 2;
        while (at + 4 <= bytes) {
            if (intAt(hex, at, 1) != 255) {
                return null;
            }
            Integer marker = intAt(hex, at + 1, 1);
            // Padding between segments
            if (marker == 255) {
                at++;
                continue;
            }
            // A frame header: c0-cf, less the three that carry tables or arithmetic coding, not a frame
            if (marker >= 192 && marker <= 207 && marker != 196 && marker != 200 && marker != 204) {
                // precision, then the height and the width, two bytes each
                return at + 9 > bytes ? null : new Size(intAt(hex, at + 7, 2), intAt(hex, at + 5, 2));
            }
            Integer length = intAt(hex, at + 2, 2);
            if (length < 2) {
                return null;
            }
            at += 2 + length;
        }
        return null;
    }

    // The unsigned number held in byteCount bytes of the file, starting at that byte. Apex cannot read a number
    // from text in base 16, so the digits are added up here.
    private static final String HEX_DIGITS = '0123456789abcdef';

    @TestVisible
    private static Integer intAt(String hex, Integer byteIndex, Integer byteCount) {
        Integer value = 0;
        Integer start = byteIndex * 2;
        for (Integer i = start; i < start + byteCount * 2; i++) {
            Integer digit = HEX_DIGITS.indexOf(hex.substring(i, i + 1));
            if (digit < 0) {
                return -1;
            }
            value = value * 16 + digit;
        }
        return value;
    }

    // =========================================================
    // THE NAME
    // =========================================================
    /**
     * The name the file is kept under: what was uploaded with the word Banner on the end, which is how the portal
     * tells the banner from every other file. A name that already ends in it is left as it is.
     */
    @TestVisible
    private static String bannerNameFor(String fileName, String extension) {
        String base = withoutExtension(fileName == null ? '' : fileName.trim());
        if (base.length() == 0) {
            base = 'Portal';
        }
        if (!base.toLowerCase().endsWith(BANNER_WORD.toLowerCase())) {
            base += ' ' + BANNER_WORD;
        }
        // Room for the extension inside the 255 characters a file name may run to
        Integer room = 255 - extension.length() - 1;
        if (base.length() > room) {
            base = base.substring(0, room);
        }
        return base + '.' + extension;
    }

    private static String withoutExtension(String fileName) {
        String name = fileName == null ? '' : fileName.trim();
        Integer dot = name.lastIndexOf('.');
        // A name that is nothing but an extension has no name in front of it
        return dot < 0 ? name : name.substring(0, dot);
    }

    private static String extensionOf(String fileName) {
        String name = fileName == null ? '' : fileName.trim();
        Integer dot = name.lastIndexOf('.');
        return dot < 0 ? '' : name.substring(dot + 1);
    }

    private static AuraHandledException userError(String message) {
        AuraHandledException error = new AuraHandledException(message);
        error.setMessage(message);
        return error;
    }
}