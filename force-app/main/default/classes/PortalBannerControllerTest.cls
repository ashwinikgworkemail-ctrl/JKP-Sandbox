// The portal's home banner. The pictures here are built byte by byte rather than uploaded: the controller reads a
// picture's width and height out of its own header, so a test picture only has to carry a true header to prove it.
@isTest
private class PortalBannerControllerTest {

    // A PNG of exactly this size: the 8 byte signature, then the IHDR chunk whose width and height these are
    private static String pngOf(Integer width, Integer height) {
        String hex = '89504e470d0a1a0a'
            + '0000000d' + '49484452'
            + fourBytes(width) + fourBytes(height)
            + '0806000000' + '00000000';
        return EncodingUtil.base64Encode(EncodingUtil.convertFromHex(hex));
    }

    // A JPEG of exactly this size: the start marker, a JFIF segment to be walked past, then the frame header
    private static String jpegOf(Integer width, Integer height) {
        String hex = 'ffd8'
            + 'ffe0' + '0010' + '4a46494600' + '0101' + '00' + '0001' + '0001' + '0000'
            + 'ffc0' + '0011' + '08' + twoBytes(height) + twoBytes(width)
            + '03' + '011100' + '021101' + '031101'
            + 'ffd9';
        return EncodingUtil.base64Encode(EncodingUtil.convertFromHex(hex));
    }

    private static String fourBytes(Integer value) {
        return twoBytes(value / 65536) + twoBytes(Math.mod(value, 65536));
    }

    private static String twoBytes(Integer value) {
        String hex = '';
        String digits = '0123456789abcdef';
        Integer left = value;
        for (Integer i = 0; i < 4; i++) {
            hex = digits.substring(Math.mod(left, 16), Math.mod(left, 16) + 1) + hex;
            left = left / 16;
        }
        return hex;
    }

    private static String errorFrom(String fileName, String picture) {
        try {
            PortalBannerController.saveBanner(fileName, picture);
            return null;
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
    }

    // ---------- reading a picture's size ----------

    @isTest
    static void readsTheSizeOutOfAPngAndAJpeg() {
        System.assertEquals(2400, PortalBannerController.sizeOf(pngOf(2400, 640)).width);
        System.assertEquals(640, PortalBannerController.sizeOf(pngOf(2400, 640)).height);
        System.assertEquals(3200, PortalBannerController.sizeOf(jpegOf(3200, 800)).width);
        System.assertEquals(800, PortalBannerController.sizeOf(jpegOf(3200, 800)).height);
        System.assertEquals(null, PortalBannerController.sizeOf(EncodingUtil.base64Encode(Blob.valueOf('not a picture'))));
    }

    @isTest
    static void readsNumbersOutOfTheHeaderBytes() {
        System.assertEquals(255, PortalBannerController.intAt('00ff00', 1, 1));
        System.assertEquals(65535, PortalBannerController.intAt('ffff', 0, 2));
        System.assertEquals(-1, PortalBannerController.intAt('zz', 0, 1), 'Not a hex digit');
    }

    // ---------- the rules ----------

    @isTest
    static void acceptsAPictureTheShapeOfTheBanner() {
        System.assertEquals(null, PortalBannerController.complaintAbout(PortalBannerController.sizeOf(pngOf(2400, 640))),
            'The size the card asks for');
        System.assertEquals(null, PortalBannerController.complaintAbout(PortalBannerController.sizeOf(pngOf(1600, 400))),
            'The smallest accepted');
        System.assertEquals(null, PortalBannerController.complaintAbout(PortalBannerController.sizeOf(pngOf(4800, 1200))),
            'A large one that is still the right shape');
    }

    @isTest
    static void refusesPicturesThatWouldNotFitTheBanner() {
        String tooSmall = errorFrom('small.png', pngOf(900, 240));
        String tooLarge = errorFrom('huge.png', pngOf(5200, 1300));
        String square = errorFrom('square.png', pngOf(1600, 1600));
        String tooTall = errorFrom('tall.jpg', jpegOf(2000, 1000));

        System.assert(tooSmall.contains('too small') && tooSmall.contains('1600 x 400'), tooSmall);
        System.assert(tooLarge.contains('too large') && tooLarge.contains('5000 x 1600'), tooLarge);
        System.assert(square.contains('wrong shape') && square.contains('2400 x 640'), square);
        System.assert(tooTall.contains('wrong shape'), tooTall);
        System.assertEquals(null, PortalBannerController.getBanner().bannerUrl, 'Nothing refused is saved');
    }

    @isTest
    static void refusesAnythingThatIsNotAPngOrJpg() {
        System.assertEquals('The banner must be a PNG, JPG or JPEG picture.', errorFrom('plan.pdf', pngOf(2400, 640)));
        System.assertEquals('The banner must be a PNG, JPG or JPEG picture.', errorFrom('logo.gif', pngOf(2400, 640)));
        System.assertEquals('The banner must be a PNG, JPG or JPEG picture.', errorFrom('no-extension', pngOf(2400, 640)));
        // Named .png but holding something else: the header is what decides
        System.assertEquals('That file is not a readable PNG or JPG picture.',
            errorFrom('pretend.png', EncodingUtil.base64Encode(Blob.valueOf('PK a zip file, renamed'))));
        System.assertEquals('Choose a PNG or JPG picture to upload.', errorFrom('empty.png', ''));
        System.assertEquals('Choose a PNG or JPG picture to upload.', errorFrom(null, pngOf(2400, 640)));
    }

    @isTest
    static void refusesAPictureOverTheSizeLimit() {
        PortalBannerController.maxBytes = 8;
        System.assertEquals('The banner must be 2 MB or smaller.', errorFrom('banner.png', pngOf(2400, 640)));
    }

    // ---------- saving ----------

    @isTest
    static void savesTheBannerAsAFileOfItsOwn() {
        Test.startTest();
        PortalBannerController.BannerView view = PortalBannerController.saveBanner('home hero.png', pngOf(2400, 640));
        Test.stopTest();

        System.assertEquals('home hero Banner.png', view.fileName, 'The word Banner goes on the end of the name');
        System.assert(view.bannerUrl.startsWith('/sfc/servlet.shepherd/version/download/'), view.bannerUrl);
        ContentVersion saved = [SELECT Title, PathOnClient, FirstPublishLocationId, ContentDocumentId
                                FROM ContentVersion WHERE IsLatest = true LIMIT 1];
        System.assertEquals('home hero Banner', saved.Title, 'The title carries it too');
        // Saved to nothing, so Salesforce puts it in the uploader's own files rather than on a record
        System.assertEquals(User.SObjectType, saved.FirstPublishLocationId.getSObjectType(),
            'A file of its own, hung off no record');
        for (ContentDocumentLink link : [SELECT LinkedEntityId FROM ContentDocumentLink
                                         WHERE ContentDocumentId = :saved.ContentDocumentId]) {
            System.assertEquals(User.SObjectType, link.LinkedEntityId.getSObjectType(),
                'Nothing is looked up to it but its owner');
        }
    }

    @isTest
    static void asecondUploadIsANewVersionOfTheSameFile() {
        Test.startTest();
        PortalBannerController.saveBanner('first.png', pngOf(2400, 640));
        Id afterFirst = [SELECT ContentDocumentId FROM ContentVersion WHERE IsLatest = true LIMIT 1].ContentDocumentId;
        PortalBannerController.BannerView view = PortalBannerController.saveBanner('second.jpg', jpegOf(3000, 800));
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM ContentDocument], 'One banner, not two');
        System.assertEquals(2, [SELECT COUNT() FROM ContentVersion WHERE ContentDocumentId = :afterFirst], 'Two versions of it');
        System.assertEquals('second Banner.jpg', view.fileName, 'The latest version is the one shown');
    }

    @isTest
    static void takesTheBannerBackOff() {
        Test.startTest();
        PortalBannerController.saveBanner('hero.png', pngOf(2400, 640));
        PortalBannerController.BannerView view = PortalBannerController.removeBanner();
        Test.stopTest();

        System.assertEquals(null, view.bannerUrl, 'No banner to show');
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocument], 'The file goes too');
        System.assertEquals(null, PortalBannerController.bannerUrlForPortal(), 'And the portal shows none');
        System.assertEquals(null, PortalBannerController.removeBanner().bannerUrl, 'Removing nothing is no error');
    }

    // ---------- which file the portal picks ----------

    // Other files in the org are passed over: one on a record, and one that is not named as a banner
    @isTest
    static void passesOverEveryOtherFile() {
        Project__c project = TestRecordDefaults.project('Banner Test Project', true);
        insert project;
        insert new List<ContentVersion>{
            // On a record, even though it is named as a banner
            new ContentVersion(Title = 'Project Banner', PathOnClient = 'project Banner.png',
                VersionData = Blob.valueOf('x'), FirstPublishLocationId = project.Id),
            // Off any record, but not named as a banner
            new ContentVersion(Title = 'Brochure', PathOnClient = 'brochure.png', VersionData = Blob.valueOf('x'))
        };

        Test.startTest();
        PortalBannerController.saveBanner('hero.png', pngOf(2400, 640));
        Test.stopTest();

        System.assertEquals('hero Banner.png', PortalBannerController.getBanner().fileName,
            'Not the one on the project, nor the brochure');
    }

    // ---------- what the portal is handed ----------

    @isTest
    static void handsThePortalThePictureItself() {
        Test.startTest();
        PortalBannerController.saveBanner('hero.png', pngOf(2400, 640));
        String url = PortalBannerController.bannerUrlForPortal();
        Test.stopTest();

        System.assert(url.startsWith('data:image/png;base64,'), 'Sent with the page, not linked: ' + url.left(40));
        System.assertEquals(pngOf(2400, 640), url.substringAfter('base64,'), 'The picture that was uploaded');
    }

    @isTest
    static void sendsNoBannerLargerThanThePageShouldCarry() {
        PortalBannerController.saveBanner('hero.png', pngOf(2400, 640));
        PortalBannerController.maxInlineBytes = 8;

        System.assertEquals(null, PortalBannerController.bannerUrlForPortal(), 'Too large to send inline');
        System.assertNotEquals(null, PortalBannerController.getBanner().bannerUrl,
            'The card still shows it; only the portal has the size limit');
    }

    // The portal's home page carries the banner to every partner
    @isTest
    static void theHomePageCarriesTheBanner() {
        Test.startTest();
        PortalBannerController.saveBanner('hero.png', pngOf(2400, 640));
        PartnerPortalDashboard.DashboardFigures figures = PartnerPortalDashboard.getDashboard();
        Test.stopTest();

        System.assert(figures.bannerUrl != null && figures.bannerUrl.startsWith('data:image/png;base64,'),
            'The home page is handed the picture');
    }

    // ---------- the name ----------

    @isTest
    static void putsTheWordBannerOnTheEndOfTheName() {
        System.assertEquals('hero Banner.png', PortalBannerController.bannerNameFor('hero.png', 'png'));
        System.assertEquals('Spring Campaign Banner.jpg', PortalBannerController.bannerNameFor('Spring Campaign.jpg', 'jpg'));
        System.assertEquals('hero Banner.png', PortalBannerController.bannerNameFor('hero Banner.png', 'png'),
            'A name that already ends in it is left alone');
        System.assertEquals('hero banner.png', PortalBannerController.bannerNameFor('hero banner.png', 'png'),
            'However it was spelled');
        System.assertEquals('Portal Banner.png', PortalBannerController.bannerNameFor('.png', 'png'),
            'A name that is only an extension');
        System.assertEquals(255, PortalBannerController.bannerNameFor('x'.repeat(300) + '.png', 'png').length(),
            'Cut to what a file name may run to');
    }

    @isTest
    static void onlyASalesforceUserSetsTheBanner() {
        System.assert(PortalBannerController.maySetTheBanner(), 'The running user is a Salesforce user');
    }
}