// The portal's Marketing and project pages (partnerWebPortalMarketingController). Every file comes with the short-lived
// address SharePoint gives for this view, as previewUrl and as mediaUrl: the link saved on a file opens for nobody
// outside the client's Microsoft 365. Each item's address is the one these tests stand in with (mockFreshLinks).
@isTest
private class partnerWebPortalMarketingControllerTest {

    private static final String SHARE_LINK = 'https://keells.sharepoint.com/:i:/s/JKPConnectDataHub/abc';
    // The ids the files have in the library, and the address SharePoint gives for each: fresh, with its own token
    private static final String ITEM_ID = 'ITEM-ABC';
    private static final String SHEET_ITEM_ID = 'ITEM-SHEET2';
    private static final String FRESH_LINK = 'https://keells.sharepoint.com/sites/JKPConnectDataHub/download.aspx?id=abc&tempauth=t1';
    private static final String FRESH_SHEET = 'https://keells.sharepoint.com/sites/JKPConnectDataHub/download.aspx?id=sheet2&tempauth=t2';

    // Stands in for the Graph call that works out a file's short-lived address, so no test calls SharePoint
    private static void mockFreshLinks() {
        SharePointLinks.testUrlByItemId = new Map<String, String>{ ITEM_ID => FRESH_LINK, SHEET_ITEM_ID => FRESH_SHEET };
    }

    @testSetup
    static void setup() {
        Project__c active = TestRecordDefaults.project('Victoria Golf Resort', true);
        Project__c inactive = TestRecordDefaults.project('Old Tower', false);
        insert new List<Project__c>{ active, inactive };

        Document__c images = new Document__c(Name = 'Project Images', Project__c = active.Id, Document_Id__c = 'IMAGES-FOLDER');
        Document__c marketing = new Document__c(Name = 'Marketing', Project__c = active.Id, Document_Id__c = 'MARKETING-FOLDER');
        Document__c legal = new Document__c(Name = 'Legal', Project__c = active.Id, Document_Id__c = 'LEGAL-FOLDER');
        insert new List<Document__c>{ images, marketing, legal };

        insert new List<Sub_Document__c>{
            new Sub_Document__c(Name = 'A1.JPG', Document__c = images.Id, Item_Id__c = ITEM_ID),
            new Sub_Document__c(Name = 'brochure.pdf', Document__c = images.Id, Item_Id__c = ITEM_ID),
            new Sub_Document__c(Name = 'brochure.pdf', Document__c = marketing.Id, Item_Id__c = ITEM_ID),
            new Sub_Document__c(Name = 'walkthrough.mp4', Document__c = marketing.Id, Item_Id__c = ITEM_ID),
            new Sub_Document__c(Name = 'contract.pdf', Document__c = legal.Id, Item_Id__c = ITEM_ID)
        };
    }

    private static Id projectId(String name) {
        return [SELECT Id FROM Project__c WHERE Name = :name WITH SYSTEM_MODE LIMIT 1].Id;
    }

    @isTest
    static void projectCardsShowOnlyImagesFromTheProjectImagesFolder() {
        mockFreshLinks();

        Test.startTest();
        List<partnerWebPortalMarketingController.ProjectCard> cards = partnerWebPortalMarketingController.getMarketingProjects();
        Integer callouts = Limits.getCallouts();
        Test.stopTest();

        System.assertEquals(0, callouts, 'The addresses come from the stand-in: nothing else calls SharePoint');
        System.assertEquals(1, cards.size(), 'Only active projects are listed');
        System.assertEquals('Victoria Golf Resort', cards[0].name);
        System.assertEquals(1, cards[0].images.size(), 'PDFs in Project Images and files in other folders are not card images');
        System.assertEquals('A1.JPG', cards[0].images[0].name);
        System.assertEquals('image', cards[0].images[0].fileType);
        System.assertEquals(FRESH_LINK, cards[0].images[0].previewUrl);
        System.assertEquals(FRESH_LINK, cards[0].images[0].mediaUrl, 'The photo is shown from the address of this view');
    }

    @isTest
    static void marketingFolderReturnsEveryFileWithItsType() {
        // A Sub Document without a link has nothing to show
        insert new Sub_Document__c(Name = 'no-link.pdf', Document__c = [SELECT Id FROM Document__c WHERE Document_Id__c = 'MARKETING-FOLDER' WITH SYSTEM_MODE].Id);
        mockFreshLinks();

        Test.startTest();
        List<partnerWebPortalMarketingController.MediaFile> files = partnerWebPortalMarketingController.getMarketingFiles(projectId('Victoria Golf Resort'));
        Integer callouts = Limits.getCallouts();
        Test.stopTest();

        System.assertEquals(0, callouts, 'The addresses come from the stand-in: nothing else calls SharePoint');
        System.assertEquals(2, files.size(), 'Only the Marketing folder is read, and only files with a link');
        Map<String, partnerWebPortalMarketingController.MediaFile> byName = new Map<String, partnerWebPortalMarketingController.MediaFile>();
        for (partnerWebPortalMarketingController.MediaFile file : files) {
            byName.put(file.name, file);
        }
        System.assertEquals('pdf', byName.get('brochure.pdf').fileType);
        System.assertEquals('video', byName.get('walkthrough.mp4').fileType);
        System.assertEquals(FRESH_LINK, byName.get('walkthrough.mp4').mediaUrl, 'A video plays from the address of this view');
        System.assertEquals(FRESH_LINK, byName.get('brochure.pdf').mediaUrl, 'A document downloads from it');
        System.assertEquals(FRESH_LINK, byName.get('brochure.pdf').previewUrl, 'and opens in a new tab from the same one');
    }

    // A file saved with an ordinary web address, not a SharePoint sharing link, is shown from that address
    private static Id subDocumentId(String name, String folder) {
        return [SELECT Id FROM Sub_Document__c WHERE Name = :name AND Document__r.Name = :folder WITH SYSTEM_MODE LIMIT 1].Id;
    }

    @isTest
    static void inactiveProjectsShowNoMarketingFiles() {
        Document__c oldMarketing = new Document__c(Name = 'Marketing', Project__c = projectId('Old Tower'), Document_Id__c = 'OLD-MARKETING');
        Document__c noProject = new Document__c(Name = 'Marketing', Document_Id__c = 'ORPHAN-MARKETING');
        insert new List<Document__c>{ oldMarketing, noProject };
        insert new List<Sub_Document__c>{
            new Sub_Document__c(Name = 'old-brochure.pdf', Document__c = oldMarketing.Id),
            new Sub_Document__c(Name = 'brochure.pdf', Document__c = noProject.Id)
        };

        Test.startTest();
        List<partnerWebPortalMarketingController.MediaFile> ofInactive = partnerWebPortalMarketingController.getMarketingFiles(projectId('Old Tower'));
        List<partnerWebPortalMarketingController.MediaFile> ofNoProject = partnerWebPortalMarketingController.getMarketingFiles(null);
        Test.stopTest();

        System.assertEquals(0, ofInactive.size(), 'A project taken off the portal shows nothing');
        System.assertEquals(0, ofNoProject.size(), 'Neither does a folder without a project');
    }

    @isTest
    static void projectsWithoutFoldersReturnEmptyLists() {
        Test.startTest();
        List<partnerWebPortalMarketingController.MediaFile> files = partnerWebPortalMarketingController.getMarketingFiles(projectId('Old Tower'));
        Test.stopTest();

        System.assertEquals(0, files.size());
    }

    @isTest
    static void listsTheAmenitiesOfAnActiveProjectWithTheirIcons() {
        Id active = projectId('Victoria Golf Resort');
        Id inactive = projectId('Old Tower');
        insert new List<Amenties__c>{
            new Amenties__c(Project__c = active, Type__c = 'Swimming Pool'),
            new Amenties__c(Project__c = active, Type__c = 'Sky Gym'),
            // No Type: its name is only an auto number, so it is not shown
            new Amenties__c(Project__c = active),
            new Amenties__c(Project__c = inactive, Type__c = 'BBQ Area')
        };

        Test.startTest();
        List<partnerWebPortalMarketingController.Amenity> amenities = partnerWebPortalMarketingController.getProjectAmenities(active);
        List<partnerWebPortalMarketingController.Amenity> ofInactive = partnerWebPortalMarketingController.getProjectAmenities(inactive);
        List<partnerWebPortalMarketingController.Amenity> none = partnerWebPortalMarketingController.getProjectAmenities(null);
        Test.stopTest();

        System.assertEquals(2, amenities.size(), 'Amenities without a Type are left out');
        Map<String, String> iconByLabel = new Map<String, String>();
        for (partnerWebPortalMarketingController.Amenity amenity : amenities) {
            iconByLabel.put(amenity.label, amenity.icon);
        }
        System.assertEquals('waves', iconByLabel.get('Swimming Pool'), 'The icon comes from the Icon formula');
        System.assertEquals('dumbbell', iconByLabel.get('Sky Gym'));
        System.assertEquals(0, ofInactive.size(), 'Inactive projects show nothing');
        System.assertEquals(0, none.size());
    }

    // The whole page in one go, with every file at the address SharePoint gave for this view: the slideshow's photo,
    // the project's own documents and each configuration's price sheet
    @isTest
    static void buildsTheWholeProjectPageWithEveryFileAtItsFreshAddress() {
        Project__c project = [SELECT Id FROM Project__c WHERE Name = 'Victoria Golf Resort' WITH SYSTEM_MODE];
        project.Project_Status__c = 'In Progress';
        project.Possession__c = Date.newInstance(2026, 7, 1);
        project.Land_Parcel__c = '4.5 Acres';
        update project;

        Document__c documents = new Document__c(Name = 'Project Documents', Project__c = project.Id, Document_Id__c = 'DOCUMENTS-FOLDER');
        insert documents;
        insert new Sub_Document__c(Name = 'site-plan.pdf', Document__c = documents.Id, Item_Id__c = ITEM_ID);

        Project_Configuration__c threeBr = new Project_Configuration__c(Project__c = project.Id, Unit_Type__c = '3 BR', Starting_Price__c = 16400000, Square_FT__c = 1560);
        Project_Configuration__c twoBr = new Project_Configuration__c(Project__c = project.Id, Unit_Type__c = '2 BR', Starting_Price__c = 9800000, Square_FT__c = 1100);
        insert new List<Project_Configuration__c>{ threeBr, twoBr };
        Document__c threeBrFolder = new Document__c(Name = 'PC-3BR', Project_Configuration__c = threeBr.Id, Document_Id__c = 'CONFIG-FOLDER');
        Document__c twoBrFolder = new Document__c(Name = 'PC-2BR', Project_Configuration__c = twoBr.Id, Document_Id__c = 'CONFIG-FOLDER-2');
        insert new List<Document__c>{ threeBrFolder, twoBrFolder };
        Sub_Document__c older = new Sub_Document__c(Name = 'price-sheet-v1.pdf', Document__c = threeBrFolder.Id,
            Item_Id__c = ITEM_ID);
        Sub_Document__c newer = new Sub_Document__c(Name = 'price-sheet-v2.pdf', Document__c = threeBrFolder.Id, Item_Id__c = SHEET_ITEM_ID);
        // The 2 BR's file was removed from it in Salesforce; the file stays in its folder
        Sub_Document__c removed = new Sub_Document__c(Name = 'old-2br-prices.pdf', Document__c = twoBrFolder.Id,
            Item_Id__c = ITEM_ID);
        insert new List<Sub_Document__c>{ older, newer, removed };
        Test.setCreatedDate(older.Id, System.now().addDays(-2));
        // The 3 BR still points at its first sheet; the newer upload in its folder is what the portal shows
        threeBr.Sub_Document__c = older.Id;
        update threeBr;
        insert new Amenties__c(Project__c = project.Id, Type__c = 'Swimming Pool');
        mockFreshLinks();

        Test.startTest();
        partnerWebPortalMarketingController.ProjectDetail detail = partnerWebPortalMarketingController.getProjectDetails(project.Id);
        Integer callouts = Limits.getCallouts();
        Test.stopTest();

        System.assertEquals(0, callouts, 'The addresses come from the stand-in: nothing else calls SharePoint');
        System.assertEquals('Victoria Golf Resort', detail.name);
        System.assertEquals('In Progress', detail.status);
        System.assertEquals(Date.newInstance(2026, 7, 1), detail.possession);
        System.assertEquals('4.5 Acres', detail.landParcel);
        System.assertEquals(1, detail.images.size(), 'Only photos from the Project Images folder');
        System.assertEquals('A1.JPG', detail.images[0].name);
        System.assertEquals(FRESH_LINK, detail.images[0].mediaUrl, 'The slideshow shows the photo from the address of this view');
        System.assertEquals(1, detail.amenities.size());
        System.assertEquals('waves', detail.amenities[0].icon);
        System.assertEquals(2, detail.configurations.size());
        System.assertEquals('2 BR', detail.configurations[0].unitType, 'In unit type order');
        System.assertEquals(null, detail.configurations[0].priceSheet, 'A configuration without a file shows none, even with files left in its folder');
        System.assertEquals(16400000, detail.configurations[1].startingPrice);
        System.assertEquals(1560, detail.configurations[1].squareFt);
        System.assertEquals('price-sheet-v2.pdf', detail.configurations[1].priceSheet.name, 'The latest upload is the price sheet');
        System.assertEquals(FRESH_SHEET, detail.configurations[1].priceSheet.previewUrl);
        System.assertEquals(FRESH_SHEET, detail.configurations[1].priceSheet.mediaUrl, 'Each file gets the address of its own item');
        System.assertEquals(1, detail.documents.size(), 'Only files from the Project Documents folder, not those of configurations');
        System.assertEquals('site-plan.pdf', detail.documents[0].name);
        System.assertEquals(FRESH_LINK, detail.documents[0].previewUrl, 'A document opens in a new tab from the address of this view');
        System.assertEquals(FRESH_LINK, detail.documents[0].mediaUrl, 'and downloads from the same one');
    }

    @isTest
    static void onlyFilesInTheConfigurationsOwnFolderArePriceSheets() {
        Id active = projectId('Victoria Golf Resort');
        // Linked by hand to a file from another folder; its own folder is empty
        insert new Project_Configuration__c(Project__c = active, Unit_Type__c = '4 BR', Sub_Document__c = subDocumentId('contract.pdf', 'Legal'));
        mockFreshLinks();

        Test.startTest();
        partnerWebPortalMarketingController.ProjectDetail detail = partnerWebPortalMarketingController.getProjectDetails(active);
        Test.stopTest();

        System.assertEquals(1, detail.configurations.size());
        System.assertEquals(null, detail.configurations[0].priceSheet, 'A Legal file never reaches the portal as a price sheet');
    }

    @isTest
    static void refusesProjectsThatAreNotActive() {
        String message;

        Test.startTest();
        try {
            partnerWebPortalMarketingController.getProjectDetails(projectId('Old Tower'));
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assert(message != null && message.contains('not available'), message);
    }

    @isTest
    static void partnersSeeThePortalWithoutRecordAccessToTheProjects() {
        Id active = projectId('Victoria Golf Resort');
        Project_Configuration__c config = new Project_Configuration__c(Project__c = active, Unit_Type__c = '3 BR', Starting_Price__c = 16400000);
        insert config;
        Document__c configFolder = new Document__c(Name = 'PC-3BR', Project_Configuration__c = config.Id, Document_Id__c = 'CONFIG-FOLDER');
        insert configFolder;
        Sub_Document__c priceSheet = new Sub_Document__c(Name = 'price-sheet.pdf', Document__c = configFolder.Id,
            Item_Id__c = ITEM_ID);
        insert priceSheet;
        config.Sub_Document__c = priceSheet.Id;
        update config;
        insert new Amenties__c(Project__c = active, Type__c = 'Sky Gym');
        mockFreshLinks();
        User partner = PartnerPortalTestUser.create();
        List<partnerWebPortalMarketingController.ProjectCard> cards;
        List<partnerWebPortalMarketingController.MediaFile> marketing;
        partnerWebPortalMarketingController.ProjectDetail detail;
        Integer callouts;

        Test.startTest();
        System.runAs(partner) {
            cards = partnerWebPortalMarketingController.getMarketingProjects();
            marketing = partnerWebPortalMarketingController.getMarketingFiles(active);
            detail = partnerWebPortalMarketingController.getProjectDetails(active);
            callouts = Limits.getCallouts();
        }
        Test.stopTest();

        System.assertEquals(0, callouts, 'The addresses come from the stand-in for a partner too');
        System.assertEquals(1, cards.size(), 'The active project is listed for partners');
        System.assertEquals(1, cards[0].images.size());
        System.assertEquals(FRESH_LINK, cards[0].images[0].mediaUrl);
        System.assertEquals(2, marketing.size());
        System.assertEquals('Victoria Golf Resort', detail.name);
        System.assertEquals(1, detail.amenities.size());
        System.assertEquals('price-sheet.pdf', detail.configurations[0].priceSheet.name);
        System.assertEquals(FRESH_LINK, detail.configurations[0].priceSheet.previewUrl);
        System.assertEquals(FRESH_LINK, detail.configurations[0].priceSheet.mediaUrl);
    }

    // An executive sees only the projects their channel head gave them: the others' pages and files are refused
    @isTest
    static void anExecutiveSeesOnlyTheProjectsTheirChannelHeadGaveThem() {
        Project__c viman = TestRecordDefaults.project('Viman Ja-Ela', true);
        insert viman;
        Document__c vimanMarketing = new Document__c(Name = 'Marketing', Project__c = viman.Id, Document_Id__c = 'VIMAN-MARKETING');
        insert vimanMarketing;
        Sub_Document__c vimanFile = new Sub_Document__c(Name = 'viman.pdf', Document__c = vimanMarketing.Id,
            Item_Id__c = ITEM_ID);
        insert vimanFile;
        insert new Amenties__c(Project__c = viman.Id, Type__c = 'Swimming Pool');
        mockFreshLinks();
        User executive = PartnerPortalTestUser.createExecutive(new List<Id>{ projectId('Victoria Golf Resort') });

        List<partnerWebPortalMarketingController.ProjectCard> cards;
        List<partnerWebPortalMarketingController.MediaFile> vimanFiles;
        List<partnerWebPortalMarketingController.Amenity> vimanAmenities;
        String detailError;
        Test.startTest();
        System.runAs(executive) {
            cards = partnerWebPortalMarketingController.getMarketingProjects();
            vimanFiles = partnerWebPortalMarketingController.getMarketingFiles(viman.Id);
            vimanAmenities = partnerWebPortalMarketingController.getProjectAmenities(viman.Id);
            try {
                partnerWebPortalMarketingController.getProjectDetails(viman.Id);
            } catch (AuraHandledException e) {
                detailError = e.getMessage();
            }
        }
        Test.stopTest();

        System.assertEquals(1, cards.size(), 'Only their project: ' + cards);
        System.assertEquals('Victoria Golf Resort', cards[0].name);
        System.assertEquals(0, vimanFiles.size(), 'Not the files of a project they were not given, nor their links');
        System.assertEquals(1, partnerWebPortalMarketingController.getMarketingFiles(viman.Id).size(), 'A channel head or JKP user sees them');
        System.assertEquals(0, vimanAmenities.size(), 'Not the amenities of a project they were not given');
        System.assertEquals(1, partnerWebPortalMarketingController.getProjectAmenities(viman.Id).size(), 'A channel head or JKP user sees them');
        System.assertEquals('This project is not available.', detailError);
    }
}