public without sharing class CustomerPortalController {

    public class MenuItem {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public String icon;
        @AuraEnabled public Integer displayOrder;
        @AuraEnabled public Boolean active;
    }

    public class HeaderData {
        @AuraEnabled public String userName;
        @AuraEnabled public String userRole;
        @AuraEnabled public String avatarUrl;
        @AuraEnabled public Integer notificationCount;
    }

    // What the bell needs: the lines to show, and the moment this login last opened the panel
    public class NotificationFeed {
        @AuraEnabled public List<NotificationItem> items = new List<NotificationItem>();
        @AuraEnabled public Datetime lastSeen;
    }

    // One line in the notifications panel: an email sent to this customer, or a Salesforce notification
    public class NotificationItem {
        @AuraEnabled public String id;
        @AuraEnabled public String title;
        @AuraEnabled public String message;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public String source;
    }

    public class PortalData {
        @AuraEnabled public List<MenuItem> menuItems;
        @AuraEnabled public HeaderData headerData;
    }


    public class ProjectImage {
        @AuraEnabled public String url;
        @AuraEnabled public Integer displayOrder;
    }

    public class Amenity {
        @AuraEnabled public String name;
        @AuraEnabled public String icon;
    }

    public class SpecItem {
        @AuraEnabled public String value;
        @AuraEnabled public String label;
    }

    public class Project {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String description;
        @AuraEnabled public String location;
        @AuraEnabled public String bhk;
        @AuraEnabled public String typeLabel;
        @AuraEnabled public String status; 
        @AuraEnabled public List<ProjectImage> images;

        @AuraEnabled public String priceCurrency;
        @AuraEnabled public String priceValue;
        @AuraEnabled public String possessionDate;
        @AuraEnabled public String homesLeft;

        @AuraEnabled public List<SpecItem> specs;

        @AuraEnabled public List<Amenity> amenities;

        @AuraEnabled public String brochureUrl;
    }


    // Not cacheable: the header shows the customer's current name and picture on every page load (a cached answer could
    // show the old picture after a reload). The profile page also updates the header at once (event 'profileupdated').
    @AuraEnabled
    public static PortalData getPortalData() {
        PortalData result = new PortalData();
        result.menuItems = getSidebarMenu();
        result.headerData = getHeaderData();
        return result;
    }

    @AuraEnabled(cacheable=true)
    public static List<MenuItem> getSidebarMenu() {
        List<MenuItem> items = new List<MenuItem>();

        items.add(buildMenuItem('Dashboard', 'dashboard', 'utility:apps', 1, true));
        items.add(buildMenuItem('My Properties', 'myProperties', 'utility:home', 2, false));
        items.add(buildMenuItem('Construction status', 'constructionStatus', 'utility:metrics', 3, false));
        items.add(buildMenuItem('My Documents', 'myDocuments', 'utility:file', 4, false));
        items.add(buildMenuItem('My Accounts', 'myAccounts', 'utility:contact', 5, false));
        items.add(buildMenuItem('Projects', 'projects', 'utility:layers', 6, false));
        items.add(buildMenuItem('My Visits', 'myVisits', 'utility:location', 7, false));
        items.add(buildMenuItem('Support', 'support', 'utility:priority', 8, false));
        items.add(buildMenuItem('Referrals', 'referrals', 'utility:people', 9, false));
        items.add(buildMenuItem('Events', 'events', 'utility:favorite', 10, false));
        items.add(buildMenuItem('FAQ\'s', 'faqs', 'utility:help', 11, false));
        items.add(buildMenuItem('Who We Are', 'aboutUs', 'utility:info', 12, false));
        items.add(buildMenuItem('Lets Talk', 'letsTalk', 'utility:chat', 13, false));
        items.add(buildMenuItem('Terms & Conditions', 'termsConditions', 'utility:contract', 14, false));
        items.add(buildMenuItem('Logout', 'logout', 'utility:logout', 15, false));
        return items;
    }

    // The signed-in user's name and the profile picture of their customer account (a data: URL, or null for the default
    // avatar); not cacheable, like getPortalData
    @AuraEnabled
    public static HeaderData getHeaderData() {
        User me = [SELECT Name, Contact.AccountId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1];
        HeaderData data = new HeaderData();
        data.userName = me.Name;
        data.userRole = 'Customer';
        data.avatarUrl = me.Contact == null ? null : photoUrlFor(me.Contact.AccountId);
        // The bell counts what the panel actually holds; the panel loads it
        data.notificationCount = null;
        return data;
    }

    // The emails sent to this customer: the ones addressed to one of their contacts, the ones a contact is named on,
    // and the ones filed against their account, their bookings or their cases. Nothing new is stored for this.
    @AuraEnabled
    public static NotificationFeed getPortalNotifications() {
        try {
            NotificationFeed feed = new NotificationFeed();
            Id accountId = getCurrentAccountId();
            if (accountId == null) {
                return feed;
            }
            feed.lastSeen = lastSeenOf();

            Set<Id> contactIds = new Set<Id>();
            Set<String> addresses = new Set<String>();
            for (Contact person : [
                SELECT Id, Email FROM Contact WHERE AccountId = :accountId WITH SYSTEM_MODE LIMIT 200
            ]) {
                contactIds.add(person.Id);
                if (String.isNotBlank(person.Email)) {
                    addresses.add(person.Email.toLowerCase());
                }
            }

            // Their account and everything an email can be filed against
            Set<Id> recordIds = new Set<Id>{ accountId };
            for (Opportunity booking : [
                SELECT Id FROM Opportunity WHERE AccountId = :accountId WITH SYSTEM_MODE LIMIT 200
            ]) {
                recordIds.add(booking.Id);
            }
            for (Case request : [
                SELECT Id FROM Case WHERE AccountId = :accountId WITH SYSTEM_MODE LIMIT 200
            ]) {
                recordIds.add(request.Id);
            }

            // Emails that name one of their contacts as a recipient
            Set<Id> messageIds = new Set<Id>();
            if (!contactIds.isEmpty()) {
                for (EmailMessageRelation relation : [
                    SELECT EmailMessageId FROM EmailMessageRelation
                    WHERE RelationId IN :contactIds WITH SYSTEM_MODE LIMIT 500
                ]) {
                    messageIds.add(relation.EmailMessageId);
                }
            }

            // An address can sit among several in ToAddress, so each one is matched on its own
            Map<String, Object> binds = new Map<String, Object>{
                'messageIds' => messageIds, 'recordIds' => recordIds
            };
            List<String> clauses = new List<String>{
                'Id IN :messageIds', 'RelatedToId IN :recordIds', 'ParentId IN :recordIds'
            };
            Integer n = 0;
            for (String address : addresses) {
                String key = 'address' + n++;
                binds.put(key, '%' + address + '%');
                clauses.add('ToAddress LIKE :' + key);
                clauses.add('CcAddress LIKE :' + key);
            }
            String soql = 'SELECT Id, Subject, TextBody, MessageDate, CreatedDate, FromName, FromAddress '
                + 'FROM EmailMessage WHERE ' + String.join(clauses, ' OR ')
                + ' ORDER BY MessageDate DESC NULLS LAST, CreatedDate DESC LIMIT 100';

            for (EmailMessage mail : (List<EmailMessage>) Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE)) {
                NotificationItem item = new NotificationItem();
                item.id = mail.Id;
                item.title = String.isBlank(mail.Subject) ? '(no subject)' : mail.Subject;
                item.message = emailPreview(mail.TextBody);
                item.createdDate = mail.MessageDate == null ? mail.CreatedDate : mail.MessageDate;
                item.source = 'email';
                feed.items.add(item);
            }
            return feed;
        } catch (Exception e) {
            throw buildAuraException('Unable to load your notifications: ' + e.getMessage());
        }
    }

    // The customer opened the panel: everything up to now has been seen. Only the running login's own row is
    // touched, and in a transaction of its own (User is a setup object: nothing else may be written with it).
    @AuraEnabled
    public static Datetime markNotificationsSeen() {
        try {
            User me = [
                SELECT Id, ContactId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
            ];
            if (me.ContactId == null) {
                // A guest session has no contact of its own, and its user row is shared by every visitor
                return null;
            }
            Datetime seenAt = Datetime.now();
            Database.update(
                new User(Id = UserInfo.getUserId(), Portal_Notifications_Last_Seen__c = seenAt),
                AccessLevel.SYSTEM_MODE
            );
            return seenAt;
        } catch (Exception e) {
            throw buildAuraException('Unable to save your notifications: ' + e.getMessage());
        }
    }

    // When this login last opened the panel; null the first time
    private static Datetime lastSeenOf() {
        List<User> me = [
            SELECT Portal_Notifications_Last_Seen__c FROM User
            WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
        ];
        return me.isEmpty() ? null : me[0].Portal_Notifications_Last_Seen__c;
    }

    // The first line or two of an email, without its markup or its signature block
    private static String emailPreview(String body) {
        if (String.isBlank(body)) {
            return '';
        }
        String text = body.stripHtmlTags().replaceAll('\\s+', ' ').trim();
        return text.length() > 160 ? text.substring(0, 160).trim() + '...' : text;
    }

    private static List<Project> buildProjects() {
        List<Project> projects = new List<Project>();

        projects.add(buildProject(
            'PRJ-001',
            'JK Kingsland',
            'A premier residential development offering modern living spaces with world-class amenities.',
            'Plot No-15, VIP Colony, Nayapally, Bhubaneswar',
            '1 BHK',
            'current',
            new List<String>{
                'https://images.unsplash.com/photo-1600585154340-be6161a56a0c?w=800',
                'https://images.unsplash.com/photo-1600596542815-ffad4c1539a9?w=800',
                'https://images.unsplash.com/photo-1600607687939-ce8a6c25118c?w=800'
            },
            'LKR', '1.20 Cr. Onwards', 'May 2025', '12',
            'Residential', '1 BHK', 'All', 'Under Construction', '650 sq ft.', 'Ground Floor',
            'https://example.com/brochures/jk-kingsland.pdf'
        ));

        projects.add(buildProject(
            'PRJ-002',
            'JK Pallaciya',
            'Contemporary apartments designed for comfort and connectivity in the heart of the city.',
            'Plot No-15, VIP Colony, Nayapally, Bhubaneswar',
            '2 BHK',
            'current',
            new List<String>{
                'https://images.unsplash.com/photo-1560518883-ce09059eeffa?w=800',
                'https://images.unsplash.com/photo-1571055107559-3e67626fa8be?w=800',
                'https://images.unsplash.com/photo-1545324418-cc1a3fa10c00?w=800'
            },
            'LKR', '1.65 Cr. Onwards', 'August 2025', '09',
            'Residential', '2 BHK', 'Family', 'Under Construction', '820 sq ft.', '3rd Floor',
            'https://example.com/brochures/jk-pallaciya.pdf'
        ));

        projects.add(buildProject(
            'PRJ-003',
            'Vipul Gardens',
            'Spacious 3 & 4 BHK residences surrounded by landscaped gardens and premium facilities.',
            'Plot No-15, VIP Colony, Nayapally, Bhubaneswar',
            '3 & 4 BHK',
            'current',
            new List<String>{
                'https://images.unsplash.com/photo-1486406146926-c627a92ad1ab?w=800',
                'https://images.unsplash.com/photo-1502672260266-1c1ef2d93688?w=800'
            },
            'LKR', '2.45 Cr. Onwards', 'December 2025', '05',
            'Residential', '3 & 4 BHK', 'Family', 'Ready to Move', '1450 sq ft.', 'Multiple',
            'https://example.com/brochures/vipul-gardens.pdf'
        ));

        projects.add(buildProject(
            'PRJ-004',
            'Sunrise Ridge Villas',
            'Exclusive villa community offering privacy, greenery and resort-style amenities.',
            'Plot No-15, VIP Colony, Nayapally',
            '2 BHK',
            'current',
            new List<String>{
                'https://images.unsplash.com/photo-1449844908441-8829872d2607?w=800',
                'https://images.unsplash.com/photo-1600047509807-ba8f99d2cdde?w=800',
                'https://images.unsplash.com/photo-1502005229762-cf1b2da7c5d6?w=800',
                'https://images.unsplash.com/photo-1523217582562-09d0def993a6?w=800'
            },
            'LKR', '1.43 Cr. Onwards', 'June 2021', '07',
            'Residential', '2 BHK', 'All', 'Under Construction', '900 sq ft.', 'Ground Floor',
            'https://example.com/brochures/sunrise-ridge-villas.pdf'
        ));

        projects.add(buildProject(
            'PRJ-005',
            'Harbourview Residency',
            'Waterfront apartments with panoramic harbour views and premium indoor amenities.',
            'Marine Drive, Colombo',
            '1 & 2 BHK',
            'upcoming',
            new List<String>{
                'https://images.unsplash.com/photo-1494526585095-c41746248156?w=800',
                'https://images.unsplash.com/photo-1512917774080-9991f1c4c750?w=800'
            },
            'LKR', '1.85 Cr. Onwards', 'March 2026', '20',
            'Residential', '1 & 2 BHK', 'All', 'Pre-Launch', '780 sq ft.', 'Multiple',
            'https://example.com/brochures/harbourview-residency.pdf'
        ));

        projects.add(buildProject(
            'PRJ-006',
            'Greenfield Enclave',
            'A sustainable community development with solar-powered common areas and rainwater harvesting.',
            'Kandy Road, Kadawatha',
            '3 BHK',
            'upcoming',
            new List<String>{
                'https://images.unsplash.com/photo-1580587771525-78b9dba3b914?w=800',
                'https://images.unsplash.com/photo-1580216643062-cf460548a66a?w=800',
                'https://images.unsplash.com/photo-1570129477492-45c003edd2be?w=800'
            },
            'LKR', '2.10 Cr. Onwards', 'January 2027', '15',
            'Residential', '3 BHK', 'Family', 'Pre-Launch', '1100 sq ft.', 'Multiple',
            'https://example.com/brochures/greenfield-enclave.pdf'
        ));

        return projects;
    }

    private static Project buildProject(String id,String name,String description,String location,String bhk,String status,List<String> imageUrls,String priceCurrency,String priceValue,String possessionDate,String homesLeft,String specType,String specBhk,String specTenants,String specAvailability,String specArea,String specSlab,String brochureUrl) {    Project p = new Project();
        p.id = id;
        p.name = name;
        p.description = description;
        p.location = location;
        p.bhk = bhk;
        p.typeLabel = 'Type';
        p.status = status;

        p.images = new List<ProjectImage>();
        Integer order = 1;
        for (String url : imageUrls) {
            ProjectImage img = new ProjectImage();
            img.url = url;
            img.displayOrder = order;
            p.images.add(img);
            order++;
        }

        p.priceCurrency = priceCurrency;
        p.priceValue = priceValue;
        p.possessionDate = possessionDate;
        p.homesLeft = homesLeft;

        p.specs = new List<SpecItem>{
            buildSpecItem(specType, 'Type'),
            buildSpecItem(specBhk, 'Type'),
            buildSpecItem(specTenants, 'Tenants'),
            buildSpecItem(specAvailability, 'Availability'),
            buildSpecItem(specArea, 'Area'),
            buildSpecItem(specSlab, 'Slab')
        };

        // p.amenities = new List<Amenity>{
        //     buildAmenity('Water for 24 Hrs', 'utility:water_drop'),
        //     buildAmenity('Garbage Collection', 'utility:delete'),
        //     buildAmenity('Park for Children', 'utility:groups'),
        //     buildAmenity('Swimming Pool', 'utility:water_body')
        // };
        //  p.amenities = new List<Amenity>{
        //     buildAmenity('Water for 24 Hrs', '🚰'),
        //     buildAmenity('Garbage Collection', '🗑️'),
        //     buildAmenity('Park for Children', '🌳'),
        //     buildAmenity('Swimming Pool', '🏊')
        // };

         p.amenities = new List<Amenity>{
            buildAmenity('Water for 24 Hrs', 'water'),
            buildAmenity('Garbage Collection', 'garbage'),
            buildAmenity('Park for Children', 'park'),
            buildAmenity('Swimming Pool', 'pool')
        };

        p.brochureUrl = brochureUrl;

        return p;
    }

    private static SpecItem buildSpecItem(String value, String label) {
        SpecItem item = new SpecItem();
        item.value = value;
        item.label = label;
        return item;
    }

    private static Amenity buildAmenity(String name, String icon) {
        Amenity amenity = new Amenity();
        amenity.name = name;
        amenity.icon = icon;
        return amenity;
    }

    private static MenuItem buildMenuItem(String label, String value, String icon, Integer displayOrder, Boolean active) {
        MenuItem item = new MenuItem();
        item.label = label;
        item.value = value;
        item.icon = icon;
        item.displayOrder = displayOrder;
        item.active = active;
        return item;
    }


      public class ReferralStep {
        @AuraEnabled public Integer stepNumber;
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public String imageUrl;  
        @AuraEnabled public String iconName;   
    }

    // Refer Now
    private static final String LEAD_QUEUE = 'Lead_Assignment_Queue';
    private static final String REFERRAL_LEAD_SOURCE = 'Referral';
    private static final String REFERRAL_LEAD_STATUS = 'New';
    // A customer's referral counts as a hot lead
    private static final String REFERRAL_CLASSIFICATION = 'Hot';
    @TestVisible private static final String REFERRAL_FIELDS_REQUIRED = 'Choose a property and enter your friend\u2019s name and mobile number.';
    @TestVisible private static final String REFERRAL_NAME_TOO_LONG = 'The name can have at most 80 characters.';
    @TestVisible private static final String REFERRAL_MOBILE_INVALID = 'Enter a valid mobile number.';
    @TestVisible private static final String REFERRAL_NOT_A_CUSTOMER = 'Only customers can refer a friend.';
    @TestVisible private static final String REFERRAL_PROJECT_UNKNOWN = 'Choose a property from the list.';
    @TestVisible private static final String REFERRAL_NOT_SAVED = 'Your referral could not be sent right now. Please try again.';

    public class ReferralRecord {
        @AuraEnabled public String id;
        @AuraEnabled public String propertyName;
        @AuraEnabled public String friendName;
        @AuraEnabled public String emailId;
        @AuraEnabled public String mobileNumber;
        @AuraEnabled public String status;
        @AuraEnabled public String referredOn;
        // Set once the lead has been converted: the opportunity it became and where that opportunity stands
        @AuraEnabled public Boolean isConverted;
        @AuraEnabled public String opportunityName;
        @AuraEnabled public String opportunityStage;
        @AuraEnabled public String opportunityAmount;
    }

    public class PropertyOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
    }

    public class ReferralSuccessData {
        @AuraEnabled public String heading;
        @AuraEnabled public String message;
        @AuraEnabled public String illustrationUrl;
    }

    // One country of the mobile number's code picker (Country_Code__mdt, the list the mobile app uses)
    public class CountryCodeOption {
        @AuraEnabled public String label;
        // "+94"
        @AuraEnabled public String dialCode;
        @AuraEnabled public String isoCode;
        // The digits a mobile number has after the code (9 for Sri Lanka); null when the country has none set
        @AuraEnabled public Integer maxLength;
        @AuraEnabled public Boolean isDefault;
    }

    public class ReferralPageData {
        @AuraEnabled public List<CountryCodeOption> countryCodes;
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public String bannerImageUrl;
        @AuraEnabled public List<ReferralStep> referralSteps;
        @AuraEnabled public List<PropertyOption> propertyOptions;
        @AuraEnabled public List<ReferralRecord> referrals;
        @AuraEnabled public ReferralSuccessData successMessage;
    }

    // Not cacheable: the page reloads this right after a referral is sent, and a cached answer would still be the
    // list from before (the new card then only appeared after a full page refresh)
    @AuraEnabled
    public static ReferralPageData getReferralPageData() {
        ReferralPageData data = new ReferralPageData();

        data.title = 'Referrals';
        data.description = 'John Keells Properties Referral Program is designed to help you earn some amazing rewards. Unlike most reward programs, we\u2019ve taken great care to ensure that the rewards you receive are in keeping with your fondness for life\u2019s finer indulgences. All you have to do is refer a friend or family member who is looking to invest in their dream property, and once their booking is confirmed, you will be rewarded with a 1% referral bonus on the property value. It really is that simple \u2014 share the opportunity, and let us take care of the rest.';

        data.bannerImageUrl = null;

        data.referralSteps = buildReferralSteps();
        data.propertyOptions = buildPropertyOptions();
        data.referrals = buildReferrals();
        data.successMessage = buildSuccessData();
        data.countryCodes = referralCountryCodes();

        return data;
    }

    // The active countries: the ones that carry an Order first (smallest first), then the rest by name. A query on
    // custom metadata does not honour ORDER BY here, so the order is made in the loop.
    private static List<CountryCodeOption> referralCountryCodes() {
        Map<String, CountryCodeOption> bySortKey = new Map<String, CountryCodeOption>();
        for (Country_Code__mdt record : [
            SELECT MasterLabel, Dial_Code__c, ISO_Code__c, Default__c, Order__c, Max_Phone_Number_Length__c
            FROM Country_Code__mdt
            WHERE Active__c = true AND Dial_Code__c != null
            WITH SYSTEM_MODE
            LIMIT 500
        ]) {
            CountryCodeOption option = new CountryCodeOption();
            option.label = record.MasterLabel;
            String dial = record.Dial_Code__c.trim();
            option.dialCode = dial.startsWith('+') ? dial : '+' + dial;
            option.isoCode = record.ISO_Code__c;
            option.maxLength = record.Max_Phone_Number_Length__c == null ? null : record.Max_Phone_Number_Length__c.intValue();
            option.isDefault = record.Default__c == true;
            String key = record.Order__c == null
                ? '1|' + record.MasterLabel
                : '0|' + String.valueOf(record.Order__c.intValue()).leftPad(5, '0') + '|' + record.MasterLabel;
            bySortKey.put(key, option);
        }
        List<String> keys = new List<String>(bySortKey.keySet());
        keys.sort();
        List<CountryCodeOption> options = new List<CountryCodeOption>();
        for (String key : keys) {
            options.add(bySortKey.get(key));
        }
        return options;
    }

    // The countries of a dial code ("+94" or "94"): one, or a few that share it (+1 United States and Canada)
    private static List<CountryCodeOption> referralCountriesOf(String dialCode) {
        List<CountryCodeOption> countries = new List<CountryCodeOption>();
        String digits = dialCode == null ? '' : dialCode.replaceAll('[^0-9]', '');
        if (String.isBlank(digits)) {
            return countries;
        }
        for (CountryCodeOption option : referralCountryCodes()) {
            if (option.dialCode.replaceAll('[^0-9]', '') == digits) {
                countries.add(option);
            }
        }
        return countries;
    }

    // "Refer Now": a Lead for the referred friend, owned by the Lead Assignment Queue, with this customer as
    // Referred By. LeadTrigger does the rest (normalised phone, the duplicate check of the lead chart, scoring).
    // mobileNumber is the whole number with its country code ("94771234567"); dialCode the code picked ("+94").
    // Without a dial code (an older page) the number is taken as it comes.
    @AuraEnabled
    public static ReferralSuccessData sendReferral(String propertyName, String friendName, String mobileNumber, String dialCode) {
        String project = propertyName == null ? '' : propertyName.trim();
        String name = friendName == null ? '' : friendName.trim();
        String mobile = mobileNumber == null ? '' : mobileNumber.trim();
        if (String.isBlank(project) || String.isBlank(name) || String.isBlank(mobile)) {
            throw buildAuraException(REFERRAL_FIELDS_REQUIRED);
        }
        if (name.length() > 80) {
            throw buildAuraException(REFERRAL_NAME_TOO_LONG);
        }
        if (mobile.replaceAll('[^0-9]', '').length() < 9) {
            throw buildAuraException(REFERRAL_MOBILE_INVALID);
        }
        // The number after the code has exactly the digits of the picked country (9 for Sri Lanka, 10 for India);
        // where countries share a code, the length of any of them
        List<CountryCodeOption> countries = referralCountriesOf(dialCode);
        if (!countries.isEmpty()) {
            String digits = mobile.replaceAll('[^0-9]', '');
            String code = countries[0].dialCode.replaceAll('[^0-9]', '');
            String local = digits.startsWith(code) ? digits.substring(code.length()) : digits;
            Boolean fits = false;
            Boolean anyLength = false;
            for (CountryCodeOption country : countries) {
                anyLength = anyLength || country.maxLength != null;
                fits = fits || country.maxLength == null || local.length() == country.maxLength;
            }
            if (anyLength && !fits) {
                CountryCodeOption country = countries[0];
                throw buildAuraException('Enter a ' + country.maxLength + '-digit mobile number for '
                    + country.label + ' (' + country.dialCode + ').');
            }
        }
        Id accountId = getCurrentAccountId();
        if (accountId == null) {
            throw buildAuraException(REFERRAL_NOT_A_CUSTOMER);
        }
        Id projectId = projectIdOf(project);
        if (projectId == null) {
            throw buildAuraException(REFERRAL_PROJECT_UNKNOWN);
        }
        Lead referred = new Lead(
            LastName = name,
            Company = name,
            Phone = mobile,
            Project__c = projectId,
            Referred_By__c = accountId,
            LeadSource = REFERRAL_LEAD_SOURCE,
            // The only sub source of Referral, as the mobile app's API_CreateReferral sets it. QA requires a sub
            // source on every lead (validation rule Sub_source_Required), so a referral without one is refused there.
            Lead_Sub_Source__c = REFERRAL_LEAD_SOURCE,
            Status = REFERRAL_LEAD_STATUS,
            Lead_Classification__c = REFERRAL_CLASSIFICATION
        );
        // As the mobile app's referral saves it
        if (!countries.isEmpty()) {
            referred.Dial_Code__c = countries[0].dialCode;
        }
        Id queueId = leadAssignmentQueueId();
        if (queueId != null) {
            referred.OwnerId = queueId;
        }
        try {
            insert as system referred;
        } catch (DmlException e) {
            // The lead chart refuses a duplicate (same phone and project): the customer is told, nothing is created
            String reason = e.getNumDml() > 0 ? e.getDmlMessage(0) : e.getMessage();
            System.debug(LoggingLevel.INFO, 'Customer Portal referral refused: ' + reason);
            throw buildAuraException(String.isBlank(reason) ? REFERRAL_NOT_SAVED : reason);
        }
        return buildSuccessData();
    }

    // The project of the Refer Now list: its Id, or its name when an older page sends that
    private static Id projectIdOf(String project) {
        if (project instanceof Id || (project.length() == 15 || project.length() == 18)) {
            try {
                Id candidate = Id.valueOf(project);
                if (candidate.getSObjectType() == Project__c.SObjectType) {
                    return candidate;
                }
            } catch (Exception ignored) {
                // not an id: the name is tried below
            }
        }
        for (Project__c found : [
            SELECT Id FROM Project__c WHERE Name = :project AND Active__c = true WITH SYSTEM_MODE LIMIT 1
        ]) {
            return found.Id;
        }
        return null;
    }

    private static Id leadAssignmentQueueId() {
        for (Group queue : [
            SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = :LEAD_QUEUE WITH SYSTEM_MODE LIMIT 1
        ]) {
            return queue.Id;
        }
        return null;
    }

    private static List<ReferralStep> buildReferralSteps() {
        List<ReferralStep> steps = new List<ReferralStep>();

        steps.add(buildStep(1, 'Invite\nA Referral', null, null, 'utility:add_contact'));
        steps.add(buildStep(2, 'Referral to Accept', null, null, 'utility:like'));
        steps.add(buildStep(3, 'Check Referral Status', null, null, 'utility:task'));
        steps.add(buildStep(4, 'On Referral Booking Confirmation\nComes The Reward !!!', null, null, 'utility:favorite'));

        return steps;
    }

    private static ReferralStep buildStep(Integer stepNumber, String title, String description, String imageUrl, String iconName) {
        ReferralStep step = new ReferralStep();
        step.stepNumber = stepNumber;
        step.title = title;
        step.description = description;
        step.imageUrl = imageUrl;
        step.iconName = iconName;
        return step;
    }

    // Every active project, as the Refer Now list
    private static List<PropertyOption> buildPropertyOptions() {
        List<PropertyOption> options = new List<PropertyOption>();
        for (Project__c project : [
            SELECT Id, Name FROM Project__c WHERE Active__c = true WITH SYSTEM_MODE ORDER BY Name
        ]) {
            options.add(buildOption(project.Name, project.Id));
        }
        return options;
    }

    private static PropertyOption buildOption(String label, String value) {
        PropertyOption opt = new PropertyOption();
        opt.label = label;
        opt.value = value;
        return opt;
    }

    // The leads this customer referred, newest first, with the opportunity when one of them was converted
    private static List<ReferralRecord> buildReferrals() {
        List<ReferralRecord> referrals = new List<ReferralRecord>();
        Id accountId = getCurrentAccountId();
        if (accountId == null) {
            return referrals;
        }
        List<Lead> leads = [
            SELECT Id, Name, Email, Phone, MobilePhone, Status, CreatedDate, Project__r.Name,
                IsConverted, ConvertedOpportunityId
            FROM Lead
            WHERE Referred_By__c = :accountId
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ];
        Set<Id> opportunityIds = new Set<Id>();
        for (Lead referred : leads) {
            if (referred.ConvertedOpportunityId != null) {
                opportunityIds.add(referred.ConvertedOpportunityId);
            }
        }
        Map<Id, Opportunity> opportunities = opportunityIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : new Map<Id, Opportunity>([
                SELECT Id, Name, StageName, Amount FROM Opportunity WHERE Id IN :opportunityIds WITH SYSTEM_MODE
            ]);
        for (Lead referred : leads) {
            ReferralRecord record = new ReferralRecord();
            record.id = referred.Id;
            record.friendName = referred.Name;
            record.emailId = referred.Email;
            record.mobileNumber = String.isNotBlank(referred.Phone) ? referred.Phone : referred.MobilePhone;
            record.propertyName = referred.Project__r == null ? '' : referred.Project__r.Name;
            record.status = referred.Status;
            record.referredOn = referred.CreatedDate == null ? '' : referred.CreatedDate.format('dd MMM yyyy');
            record.isConverted = referred.IsConverted;
            Opportunity booking = opportunities.get(referred.ConvertedOpportunityId);
            if (booking != null) {
                record.opportunityName = booking.Name;
                record.opportunityStage = booking.StageName;
                record.opportunityAmount = booking.Amount == null ? null : fmtMoney(booking.Amount);
            }
            referrals.add(record);
        }
        return referrals;
    }

    private static ReferralRecord buildReferral(String id, String propertyName, String friendName, String emailId, String mobileNumber, String status) {
        ReferralRecord rec = new ReferralRecord();
        rec.id = id;
        rec.propertyName = propertyName;
        rec.friendName = friendName;
        rec.emailId = emailId;
        rec.mobileNumber = mobileNumber;
        rec.status = status;
        return rec;
    }

    private static ReferralSuccessData buildSuccessData() {
        ReferralSuccessData success = new ReferralSuccessData();
        // Figma p77
        success.heading = 'Referral Sent';
        success.message = 'Congratulations! Your referral has been successfully submitted. We appreciate your support '
            + 'in recommending John Keells Properties to others.';
        success.illustrationUrl = '/resource/ReferralSuccessIllustration';
        return success;
    }

     public class BankDetails {
        @AuraEnabled public String accountName;
        @AuraEnabled public String accountNo;
        @AuraEnabled public String bankName;
        @AuraEnabled public String branchName;
        @AuraEnabled public String swiftCode;
    }
 
    public class BookingDetail {
        @AuraEnabled public String id;
        @AuraEnabled public String description;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public String carParks;
        @AuraEnabled public String type;
        @AuraEnabled public String spaDate;
        @AuraEnabled public String flatVilla;
        @AuraEnabled public String towerBlockVilla;
        @AuraEnabled public String squareFeet;
        @AuraEnabled public String purchasedPrice;
        @AuraEnabled public String escrowAccountNumber;
        @AuraEnabled public BankDetails bankDetails;
        // The Sales Order No. SAP gave the booking; blank until SAP sends it
        @AuraEnabled public String salesOrderNo;
        // A booking is paid into an escrow account or into the project's bank account, never both: true shows the
        // Escrow Account No., false the Bank Details
        @AuraEnabled public Boolean hasEscrow = false;
    }
 
    public class PaymentPlanRow {
        @AuraEnabled public String description;
        @AuraEnabled public String percentage;
        @AuraEnabled public String trancheDate;
        @AuraEnabled public String amount;
    }
 
    public class Applicant {
        @AuraEnabled public String name;
        @AuraEnabled public String applicantType; 
        @AuraEnabled public String avatar;        
        @AuraEnabled public String dateOfBirth;
        @AuraEnabled public String mobileNumber;
        @AuraEnabled public String email;
        @AuraEnabled public String address;
        @AuraEnabled public String nic;
        @AuraEnabled public String tin;
        @AuraEnabled public String passport;
        @AuraEnabled public String companyName;
        @AuraEnabled public String vatNumber;
        @AuraEnabled public String businessRegistrationNumber;
    }
 
    public class MyProperty {
        @AuraEnabled public String id;
        @AuraEnabled public String projectName;
        @AuraEnabled public String projectId;
        @AuraEnabled public String description;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public String carParks;
        @AuraEnabled public String type;
        @AuraEnabled public List<Applicant> applicants;
        @AuraEnabled public List<BookingDetail> bookingDetails;
        @AuraEnabled public List<PaymentPlanRow> paymentPlan;
        @AuraEnabled public String paymentPlanTotal;
        // The booking's currency, for the payment plan's "Amount(LKR)" heading
        @AuraEnabled public String currencyCode;
    }
 
    public class MyPropertiesPageData {
        @AuraEnabled public String pageTitle;
        @AuraEnabled public String description;
        @AuraEnabled public List<PropertyOption> projectFilters;
        @AuraEnabled public List<MyProperty> properties;
    }
 
   @AuraEnabled(cacheable=true)
    public static MyPropertiesPageData getMyProperties() {
        MyPropertiesPageData data = new MyPropertiesPageData();
        data.pageTitle = 'My Properties';
        data.description = 'Easily manage your property bookings with John Keells Properties. View your current reservations, check the status of your applications, and stay updated on the next steps. Our dedicated team is here to ensure a smooth and hassle-free booking experience. For any assistance, feel free to contact our support team anytime.';
        data.projectFilters = new List<PropertyOption>();
        data.properties = new List<MyProperty>();

        Id accountId = getCurrentAccountId();
        if (accountId == null) return data;

        // Car parks come from the customer's booking of the unit (its latest one), not the unit.
        Map<Id, Decimal> carParksByUnit = new Map<Id, Decimal>();
        for (Opportunity o : [SELECT Unit__c, No_Of_Car_Parks__c FROM Opportunity WHERE AccountId = :accountId AND Unit__c != null WITH SYSTEM_MODE ORDER BY CreatedDate DESC]) {
            if (!carParksByUnit.containsKey(o.Unit__c)) {
                carParksByUnit.put(o.Unit__c, o.No_Of_Car_Parks__c);
            }
        }
        Set<Id> unitIds = carParksByUnit.keySet();
        if (unitIds.isEmpty()) return data;

        Map<Id, String> projectNames = new Map<Id, String>();
        for (Unit__c u : [SELECT Id, Unit_Name_Code__c, Unit_Type__c, Floor__r.Block__r.Project__c, Floor__r.Block__r.Project__r.Name FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE ORDER BY Unit_Name_Code__c]) {
            Project__c prj = (u.Floor__r != null && u.Floor__r.Block__r != null)? u.Floor__r.Block__r.Project__r : null;

            MyProperty p = new MyProperty();
            p.id          = u.Id;                      
            p.projectId   = prj != null ? prj.Id : null; 
            p.projectName = prj != null ? prj.Name : '';
            p.description = p.projectName;
            p.unitNumber  = u.Unit_Name_Code__c;
            p.carParks    = fmtNumber(carParksByUnit.get(u.Id));
            p.type        = picklistLabel(Unit__c.Unit_Type__c, u.Unit_Type__c);
            data.properties.add(p);

            if (prj != null && !projectNames.containsKey(prj.Id)) {
                projectNames.put(prj.Id, prj.Name);
                data.projectFilters.add(buildOption(prj.Name, String.valueOf(prj.Id)));
            }
        }
        return data;
    }

    /**
     * One property's details as the mobile app shows them (API_PropertyDetails): the applicants, the booking and the
     * payment plan of the customer's own booking of that unit, with amounts in the booking's own currency.
     */
    @AuraEnabled(cacheable=true)
    public static MyProperty getMyPropertyDetails(String propertyId) {
        Opportunity booking = bookingOfMyUnit(propertyId);
        if (booking == null) {
            throw buildAuraException('Property not found.');
        }
        Unit__c unit = booking.Unit__r;
        String currencyCode = booking.CurrencyIsoCode;

        MyProperty prop = new MyProperty();
        prop.id = booking.Unit__c;
        prop.projectName = projectNameOf(unit);
        prop.description = prop.projectName;
        prop.unitNumber = unit.Unit_Name_Code__c;
        prop.carParks = fmtNumber(booking.No_Of_Car_Parks__c);
        prop.type = picklistLabel(Unit__c.Unit_Type__c, unit.Unit_Type__c);
        prop.currencyCode = currencyCode;

        // The Primary Applicant first, then the others in the order they were added. When no applicant record is
        // flagged primary, the booking's own customer is the primary one and is shown first.
        prop.applicants = new List<Applicant>();
        List<Account> people = new List<Account>();
        List<Applicant__c> applicantRecords = [
            SELECT Account__c, IsPrimary__c, Account__r.Name, Account__r.Phone, Account__r.Email__c,
                   Account__r.ShippingStreet, Account__r.ShippingCity, Account__r.ShippingCountry,
                   Account__r.TIN_Tax_Identification_Number__c, Account__r.Passport__c, Account__r.NIC_Number__c,
                   Account__r.Date_Of_Birth__c
            FROM Applicant__c
            WHERE Opportunity__c = :booking.Id
            WITH SYSTEM_MODE
            ORDER BY IsPrimary__c DESC, CreatedDate ASC, Name ASC
        ];
        Boolean primaryFlagged = !applicantRecords.isEmpty() && applicantRecords[0].IsPrimary__c == true;
        if (!primaryFlagged && booking.Account != null) {
            people.add(booking.Account);
        }
        for (Applicant__c ap : applicantRecords) {
            if (primaryFlagged || ap.Account__c == null || ap.Account__c != booking.AccountId) {
                people.add(ap.Account__r);
            }
        }
        Integer pos = 0;
        for (Account person : people) {
            prop.applicants.add(applicantOf(person, pos++));
        }

        // The booking's payment schedule, one line per milestone under the milestone's own name. The tranche date is
        // the milestone's Pay Date, as the mobile app shows it (API_PropertyDetails); blank until one is set.
        prop.paymentPlan = new List<PaymentPlanRow>();
        Decimal total = 0;
        for (Payment_Schedule__c s : [
            SELECT Name, Installment__c, Pay_Date__c, Total_Amount_Inclusive_Of_Tax__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :booking.Id
            WITH SYSTEM_MODE
            ORDER BY Installment_Sequence__c ASC NULLS LAST, CreatedDate ASC
        ]) {
            PaymentPlanRow r = new PaymentPlanRow();
            r.description = s.Name;
            r.percentage = fmtNumber(s.Installment__c);
            r.trancheDate = fmtDate(s.Pay_Date__c);
            r.amount = money(s.Total_Amount_Inclusive_Of_Tax__c, currencyCode, 2);
            prop.paymentPlan.add(r);
            total += orZero(s.Total_Amount_Inclusive_Of_Tax__c);
        }
        prop.paymentPlanTotal = prop.paymentPlan.isEmpty() ? '' : money(total, currencyCode, 2);

        List<Escrow_Account__c> escrow = [
            SELECT Account_Number__c FROM Escrow_Account__c
            WHERE (Opportunity__c = :booking.Id OR (Opportunity__c = null AND Unit__c = :booking.Unit__c))
                AND Status__c = true
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];

        BookingDetail b = new BookingDetail();
        b.id = booking.Unit__c;
        b.description = prop.projectName;
        b.unitNumber = unit.Unit_Name_Code__c;
        b.carParks = prop.carParks;
        b.type = prop.type;
        b.spaDate = fmtDate(booking.SPA_Signed_Date__c);
        b.towerBlockVilla = unit.Floor__r?.Block__r?.Name;
        b.squareFeet = fmtNumber(unit.Super_Built_Up_Area_sq_ft__c);
        b.purchasedPrice = money(booking.Total_Amount_Including_Tax__c, currencyCode, 2);
        b.salesOrderNo = booking.SAP_Sales_Order_No__c;
        b.hasEscrow = !escrow.isEmpty();
        b.escrowAccountNumber = escrow.isEmpty() || escrow[0].Account_Number__c == null
            ? '' : escrow[0].Account_Number__c.toPlainString();
        // Without an escrow account the booking is paid into the bank account mapped on it (the project's account)
        b.bankDetails = new BankDetails();
        Bank_Detail__c bank = b.hasEscrow ? null : (booking.Bank_Detail__c != null ? booking.Bank_Detail__r : projectBankOf(booking));
        if (bank != null) {
            b.bankDetails.accountName = bank.Account_Holder_Name__c;
            b.bankDetails.accountNo = bank.Account_Number__c;
            b.bankDetails.bankName = bank.Bank_Name__c;
            b.bankDetails.branchName = bank.Branch_Name__c;
            b.bankDetails.swiftCode = bank.Swift_Code__c;
        }
        prop.bookingDetails = new List<BookingDetail>{ b };
        return prop;
    }

    // A booking made before its collection account was mapped: the project's one active bank account in the booking's
    // currency, the account OpportunityDepositStage.mapVirtualAccount maps (none when there is not exactly one)
    private static Bank_Detail__c projectBankOf(Opportunity booking) {
        Id projectId = booking.Project__c != null ? booking.Project__c : booking.Unit__r?.Floor__r?.Block__r?.Project__c;
        if (projectId == null) {
            return null;
        }
        List<Bank_Detail__c> accounts = [
            SELECT Account_Holder_Name__c, Account_Number__c, Bank_Name__c, Branch_Name__c, Swift_Code__c
            FROM Bank_Detail__c
            WHERE Project__c = :projectId AND Active__c = true AND CurrencyIsoCode = :booking.CurrencyIsoCode
            WITH SYSTEM_MODE
            LIMIT 2
        ];
        return accounts.size() == 1 ? accounts[0] : null;
    }

    // One applicant card: the person's (or company's) details from their account
    private static Applicant applicantOf(Account person, Integer pos) {
        Applicant a = new Applicant();
        a.applicantType = ordinal(pos) + ' Applicant';
        if (person != null) {
            a.name = person.Name;
            a.mobileNumber = person.Phone;
            a.email = person.Email__c;
            a.address = joinNonBlank(new List<String>{ person.ShippingStreet, person.ShippingCity, person.ShippingCountry });
            a.tin = person.TIN_Tax_Identification_Number__c;
            a.passport = person.Passport__c;
            a.nic = person.NIC_Number__c;
            a.dateOfBirth = fmtDate(person.Date_Of_Birth__c);
        }
        return a;
    }

    // Stage of a cancelled booking. It is still the customer's (the mobile app shows it too), but a live one wins.
    private static final String CANCELLED_BOOKING = 'Cancelled';
    private static final String PROPERTY_NOT_YOURS = 'We could not find this property on your account. Please go back and try again.';

    /**
     * The signed-in customer's booking of one of their units: the live one when there is one, otherwise the latest.
     * Null when the unit is not theirs or the id is not a unit's. It carries everything My Properties and My Accounts
     * show of a booking.
     */
    private static Opportunity bookingOfMyUnit(String unitIdText) {
        Id accountId = getCurrentAccountId();
        Id unitId = unitIdOf(unitIdText);
        if (accountId == null || unitId == null) {
            return null;
        }
        Opportunity latest;
        for (Opportunity booking : [
            SELECT Id, StageName, CurrencyIsoCode, SPA_Signed_Date__c, No_Of_Car_Parks__c,
                   Total_Amount_Including_Tax__c, Addition_Car_Park_Cost__c, Total_Value_Billed__c, Total_Amount_Paid__c,
                   Total_Amount_Due__c, Total_Interest_Accumulated__c, Total_Payable__c,
                   Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Unit_Type__c, Unit__r.Super_Built_Up_Area_sq_ft__c,
                   Unit__r.Floor__r.Block__r.Name, Unit__r.Floor__r.Block__r.Project__r.Name, SAP_Sales_Order_No__c,
                   Project__c, Unit__r.Floor__r.Block__r.Project__c, Bank_Detail__c,
                   Bank_Detail__r.Account_Holder_Name__c, Bank_Detail__r.Account_Number__c, Bank_Detail__r.Bank_Name__c,
                   Bank_Detail__r.Branch_Name__c, Bank_Detail__r.Swift_Code__c,
                   AccountId, Account.Name, Account.Phone, Account.Email__c, Account.ShippingStreet, Account.ShippingCity,
                   Account.ShippingCountry, Account.TIN_Tax_Identification_Number__c, Account.Passport__c,
                   Account.NIC_Number__c, Account.Date_Of_Birth__c
            FROM Opportunity
            WHERE AccountId = :accountId AND Unit__c = :unitId
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ]) {
            if (booking.StageName != CANCELLED_BOOKING) {
                return booking;
            }
            if (latest == null) {
                latest = booking;
            }
        }
        return latest;
    }

    // A unit's id from the page, or null for anything else
    private static Id unitIdOf(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id candidate = Id.valueOf(value.trim());
            return candidate.getSObjectType() == Unit__c.SObjectType ? candidate : null;
        } catch (Exception notAnId) {
            return null;
        }
    }

    private static String projectNameOf(Unit__c unit) {
        return unit?.Floor__r?.Block__r?.Project__r?.Name;
    }

    private static Decimal orZero(Decimal value) {
        return value == null ? 0 : value;
    }

    /**
     * "LKR 1,234,567" (decimals 0) or "LKR 1,234,567.00" (decimals 2), the currency taken from the record, never
     * assumed. Grouped by hand so the text is the same whatever the viewer's locale. Blank when there is no amount.
     */
    private static String money(Decimal amount, String currencyCode, Integer decimals) {
        if (amount == null) {
            return '';
        }
        String plain = amount.setScale(decimals, RoundingMode.HALF_UP).abs().toPlainString();
        String whole = plain.contains('.') ? plain.substringBefore('.') : plain;
        String fraction = plain.contains('.') ? '.' + plain.substringAfter('.') : '';
        String grouped = '';
        for (Integer i = 0; i < whole.length(); i++) {
            Integer left = whole.length() - i;
            grouped += whole.substring(i, i + 1);
            if (left > 1 && Math.mod(left - 1, 3) == 0) {
                grouped += ',';
            }
        }
        Boolean negative = amount.setScale(decimals, RoundingMode.HALF_UP) < 0;
        return (String.isBlank(currencyCode) ? '' : currencyCode + ' ') + (negative ? '-' : '') + grouped + fraction;
    }

    private static Id getCurrentAccountId() {
        List<User> us = [SELECT Contact.AccountId FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        return (us.isEmpty() || us[0].Contact == null) ? null : us[0].Contact.AccountId;
    }
    private static String fmtDate(Date d) {
        return d == null ? '' : Datetime.newInstance(d, Time.newInstance(0,0,0,0)).format('dd/MM/yyyy');
    }
    // 2 rather than 2.0, 720.5 as it is; blank when there is no value.
    private static String fmtNumber(Decimal v) {
        return v == null ? '' : v.stripTrailingZeros().toPlainString();
    }
    private static String fmtMoney(Decimal v) {
        return v == null ? '' : 'LKR ' + v.setScale(2, RoundingMode.HALF_UP).format();
    }
    private static String ordinal(Integer i) {
        List<String> w = new List<String>{'First','Second','Third','Fourth','Fifth'};
        return i < w.size() ? w[i] : String.valueOf(i + 1) + 'th';
    }
    private static String picklistLabel(Schema.SObjectField f, String v) {
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.getValue() == v) return e.getLabel();
        }
        return v;
    }
    private static String joinNonBlank(List<String> parts) {
        List<String> out = new List<String>();
        for (String s : parts) if (String.isNotBlank(s)) out.add(s);
        return String.join(out, ', ');
    }

    // The address every photo on these project cards is shown from, by Sub Document id. The link saved on a Sub
    // Document opens only for somebody signed in to the client's Microsoft 365, which a customer never is, so the
    // page asks SharePoint for an address of its own instead - once for all the photos of all the cards together.
    private static Map<Id, String> photoUrlsOf(List<partnerWebPortalMarketingController.ProjectCard> cards) {
        Set<Id> fileIds = new Set<Id>();
        for (partnerWebPortalMarketingController.ProjectCard card : cards) {
            for (partnerWebPortalMarketingController.MediaFile file : card.images) {
                if (file.id != null) {
                    fileIds.add(file.id);
                }
            }
        }
        if (fileIds.isEmpty()) {
            return new Map<Id, String>();
        }
        return SharePointLinks.urlsFor([
            SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id IN :fileIds WITH SYSTEM_MODE
        ]);
    }
 

   public class ConstructionImage {
        @AuraEnabled public String id;
        @AuraEnabled public String imageUrl;
    }

    public class ConstructionVideo {
        @AuraEnabled public String id;
        @AuraEnabled public String thumbnailUrl;
        @AuraEnabled public String videoUrl;
    }

    public class ConstructionUpdate {
        @AuraEnabled public String id;
        @AuraEnabled public String monthLabel;
        @AuraEnabled public List<ConstructionImage> images;
        @AuraEnabled public List<ConstructionVideo> videos;
    }

    public class ConstructionProject {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String address;
        @AuraEnabled public String unitNumber;
        // The unit's block code, as the mobile app shows it next to the unit
        @AuraEnabled public String block;
        @AuraEnabled public List<ConstructionImage> images;
        // The unit's own Construction Progress (0-100, up to 2 decimals), as the mobile app gets it; blank when
        // nobody has filled it in
        @AuraEnabled public Decimal progress;
        @AuraEnabled public List<ConstructionUpdate> updates;
    }

    public class ConstructionStatusPageData {
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public List<ConstructionProject> projects;
    }

    @AuraEnabled(cacheable=true)
    public static ConstructionStatusPageData getConstructionStatus() {
        ConstructionStatusPageData data = new ConstructionStatusPageData();

        data.title = 'Construction Status';
        data.description = 'Stay updated with John Keells Properties\'s latest project developments. Track the progress of your project, receive timely updates on milestones, and stay informed about upcoming phases. Our team is dedicated to providing you with transparent and regular project updates. For any inquiries or further information, please contact our support team.';

        data.projects = buildConstructionProjects();

        return data;
    }

    // The construction status the mobile app shows (API_ConstructionStatus and API_ConstructionStatusDetails, as the
    // mobile team changed them on 2026-12-23): ONE CARD PER UNIT the customer has a booking on, whatever the booking's
    // stage, counted once however many bookings point at it, and only in projects that already have a project update.
    // Each card carries that unit's own Construction Progress, not the project's completion. Cards are in project
    // name, then unit order. The project's photos, and each of its updates with the photos and videos uploaded into
    // that update's SharePoint folder (Sub Documents), are shown on every unit card of that project.
    private static List<ConstructionProject> buildConstructionProjects() {
        List<ConstructionProject> cards = new List<ConstructionProject>();
        Id accountId = getCurrentAccountId();
        if (accountId == null) {
            return cards;
        }

        Set<Id> unitIds = new Set<Id>();
        for (Opportunity booking : [
            SELECT Unit__c FROM Opportunity WHERE AccountId = :accountId AND Unit__c != null WITH SYSTEM_MODE
        ]) {
            unitIds.add(booking.Unit__c);
        }
        if (unitIds.isEmpty()) {
            return cards;
        }

        // The unit's project is the one its floor's block belongs to, as the app reads it
        Set<Id> projectIds = new Set<Id>();
        for (Unit__c unit : [
            SELECT Floor__r.Block__r.Project__c FROM Unit__c
            WHERE Id IN :unitIds AND Floor__r.Block__r.Project__c != null
            WITH SYSTEM_MODE
        ]) {
            projectIds.add(unit.Floor__r.Block__r.Project__c);
        }
        Set<Id> updatedProjectIds = new Set<Id>();
        if (!projectIds.isEmpty()) {
            for (AggregateResult row : [
                SELECT Project__c FROM Project_Updates__c WHERE Project__c IN :projectIds
                WITH SYSTEM_MODE GROUP BY Project__c
            ]) {
                updatedProjectIds.add((Id) row.get('Project__c'));
            }
        }
        if (updatedProjectIds.isEmpty()) {
            return cards;
        }

        Map<Id, Project__c> projectRecords = new Map<Id, Project__c>([
            SELECT Id, Name, Project_Location__c, Project_Location__Street__s, Project_Location__City__s,
                Project_Location__StateCode__s, Project_Location__PostalCode__s, Project_Location__CountryCode__s
            FROM Project__c
            WHERE Id IN :updatedProjectIds
            WITH SYSTEM_MODE
        ]);

        Map<Id, List<ConstructionProject>> cardsByProject = new Map<Id, List<ConstructionProject>>();
        for (Unit__c unit : [
            SELECT Id, Unit_Name_Code__c, Construction_Progress__c, Floor__r.Block__r.Project__c,
                Floor__r.Block__r.Block_Code__c
            FROM Unit__c
            WHERE Id IN :unitIds AND Floor__r.Block__r.Project__c IN :updatedProjectIds
            WITH SYSTEM_MODE
            ORDER BY Floor__r.Block__r.Project__r.Name ASC, Unit_Name_Code__c ASC, Id ASC
            LIMIT 200
        ]) {
            Project__c project = projectRecords.get(unit.Floor__r.Block__r.Project__c);
            ConstructionProject card = new ConstructionProject();
            card.id = unit.Id;
            card.name = project.Name;
            card.address = joinNonBlank(new List<String>{
                withoutTrailingComma(project.Project_Location__Street__s),
                withoutTrailingComma(project.Project_Location__City__s),
                withoutTrailingComma(project.Project_Location__StateCode__s),
                withoutTrailingComma(project.Project_Location__PostalCode__s),
                withoutTrailingComma(project.Project_Location__CountryCode__s)
            });
            card.unitNumber = unit.Unit_Name_Code__c;
            String blockCode = unit.Floor__r.Block__r.Block_Code__c;
            card.block = String.isNotBlank(blockCode) ? blockCode.trim() : null;
            card.progress = unit.Construction_Progress__c;
            card.images = new List<ConstructionImage>();
            card.updates = new List<ConstructionUpdate>();
            cards.add(card);
            if (!cardsByProject.containsKey(project.Id)) {
                cardsByProject.put(project.Id, new List<ConstructionProject>());
            }
            cardsByProject.get(project.Id).add(card);
        }
        if (cards.isEmpty()) {
            return cards;
        }

        // The project photos the Projects page shows, for each card's own carousel
        List<Project__c> shownProjects = new List<Project__c>();
        for (Id projectId : cardsByProject.keySet()) {
            shownProjects.add(projectRecords.get(projectId));
        }
        List<partnerWebPortalMarketingController.ProjectCard> photoCards =
            partnerWebPortalMarketingController.cardsFor(shownProjects);
        Map<Id, String> photoUrls = photoUrlsOf(photoCards);
        for (partnerWebPortalMarketingController.ProjectCard photoCard : photoCards) {
            List<ConstructionProject> unitCards = cardsByProject.get(photoCard.id);
            if (unitCards == null) {
                continue;
            }
            for (ConstructionProject unitCard : unitCards) {
                Integer order = 1;
                for (partnerWebPortalMarketingController.MediaFile file : photoCard.images) {
                    String url = photoUrls.get(file.id);
                    if (String.isNotBlank(url)) {
                        ConstructionImage image = new ConstructionImage();
                        image.id = unitCard.id + '-IMG-' + order++;
                        image.imageUrl = url;
                        unitCard.images.add(image);
                    }
                }
            }
        }

        // The updates of those projects, newest first, and the files uploaded into each update's folder
        Map<Id, ConstructionUpdate> updatesById = new Map<Id, ConstructionUpdate>();
        Map<Id, List<ConstructionUpdate>> updatesByProject = new Map<Id, List<ConstructionUpdate>>();
        for (Project_Updates__c record : [
            SELECT Id, Name, Name__c, Project__c, CreatedDate
            FROM Project_Updates__c
            WHERE Project__c IN :cardsByProject.keySet()
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 500
        ]) {
            ConstructionUpdate entry = new ConstructionUpdate();
            entry.id = record.Id;
            entry.monthLabel = String.isNotBlank(record.Name__c)
                ? record.Name__c : record.CreatedDate.format('MMMM yyyy') + ' Updates';
            entry.images = new List<ConstructionImage>();
            entry.videos = new List<ConstructionVideo>();
            updatesById.put(record.Id, entry);
            if (!updatesByProject.containsKey(record.Project__c)) {
                updatesByProject.put(record.Project__c, new List<ConstructionUpdate>());
            }
            updatesByProject.get(record.Project__c).add(entry);
        }
        for (Id projectId : updatesByProject.keySet()) {
            for (ConstructionProject unitCard : cardsByProject.get(projectId)) {
                unitCard.updates = updatesByProject.get(projectId);
            }
        }
        if (updatesById.isEmpty()) {
            return cards;
        }

        // Only files that really sit in the update's SharePoint folder. A Sub Document without a folder was
        // typed in by hand before the folders existed and has no file behind it, so the portal leaves it out.
        List<Sub_Document__c> updateFiles = [
            SELECT Id, Name, Item_Id__c, Project_Updates__c
            FROM Sub_Document__c
            WHERE Project_Updates__c IN :updatesById.keySet()
                AND Item_Id__c != null
                AND Document__c != null
            WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC
            LIMIT 2000
        ];
        // Every file's address worked out together, so a year of updates still costs one ask to SharePoint
        Map<Id, String> updateFileUrls = SharePointLinks.urlsFor(updateFiles);
        for (Sub_Document__c file : updateFiles) {
            ConstructionUpdate entry = updatesById.get(file.Project_Updates__c);
            if (entry == null) {
                continue;
            }
            String extension = fileExtension(file.Name);
            if (CONSTRUCTION_VIDEO_TYPES.contains(extension)) {
                ConstructionVideo video = new ConstructionVideo();
                video.id = file.Id;
                video.videoUrl = updateFileUrls.get(file.Id);
                video.thumbnailUrl = null;
                entry.videos.add(video);
            } else if (CONSTRUCTION_IMAGE_TYPES.contains(extension)) {
                ConstructionImage image = new ConstructionImage();
                image.id = file.Id;
                image.imageUrl = updateFileUrls.get(file.Id);
                entry.images.add(image);
            }
            // Anything else (a PDF, a document) is kept out of the photo grid
        }
        return cards;
    }

    private static final Set<String> CONSTRUCTION_IMAGE_TYPES = new Set<String>{
        'jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'svg', 'heic'
    };
    private static final Set<String> CONSTRUCTION_VIDEO_TYPES = new Set<String>{
        'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v'
    };

    // "site-photo-3.JPG" -> "jpg"
    private static String fileExtension(String fileName) {
        if (String.isBlank(fileName)) {
            return '';
        }
        Integer dot = fileName.lastIndexOf('.');
        return dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase().trim();
    }


        
    public class AccountImage {
        @AuraEnabled public String url;
        @AuraEnabled public Integer displayOrder;
    }
    
    public class MyAccountCard {
        @AuraEnabled public String id;
        @AuraEnabled public String projectName;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public String filterValue;
        @AuraEnabled public List<AccountImage> images;
    }
    
    public class AccountSummary {
        @AuraEnabled public String totalValueBilled;
        @AuraEnabled public String totalAmountPaid;
        @AuraEnabled public String totalAmountDue;
        @AuraEnabled public String percentagePaid;
        @AuraEnabled public String totalInterestAccumulated;
        @AuraEnabled public String customisationCharges;
        @AuraEnabled public String purchasedPrice;
        @AuraEnabled public String totalPayable;
        @AuraEnabled public String downloadUrl;
    }
    
    public class PayableItem {
        @AuraEnabled public String id;
        @AuraEnabled public String type;
        // The heading figure ("Utility : LKR 10,500"): the charge's receipts added up, as the mobile app shows it
        @AuraEnabled public String amount;
        // "LKR 10,500 , 24/05/2026": the same sum, dated the booking's SPA signing (invoiced) and the latest receipt
        // (paid), as the mobile app shows it
        @AuraEnabled public String totalInvoiced;
        @AuraEnabled public String totalPaid;
        @AuraEnabled public String status;
        @AuraEnabled public String dueDate;
        @AuraEnabled public String description;
        @AuraEnabled public String details;
    }
    
    public class MyAccountDetails {
        @AuraEnabled public String id;
        @AuraEnabled public String projectName;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public AccountSummary accountSummary;
        @AuraEnabled public List<PayableItem> payables;
    }
    
    public class MyAccountsPageData {
        @AuraEnabled public String pageTitle;
        @AuraEnabled public String description;
        @AuraEnabled public List<PropertyOption> projectFilters;
        @AuraEnabled public List<MyAccountCard> accounts;
    }
    
    
    @AuraEnabled(cacheable=true)
    public static MyAccountsPageData getMyAccountsPageData() {
        MyAccountsPageData data = new MyAccountsPageData();
    
        data.pageTitle = 'Accounts';
        data.description = 'Access and manage your customer documents with John Keells Properties below. '
            + 'Stay informed on contracts, agreements, and customer records securely. Our platform ensures '
            + 'easy navigation and secure document handling. For any questions or additional assistance, '
            + 'please don\u2019t hesitate to contact our support team.';
    
        data.accounts = buildMyAccountCards();
        // The filter offers the projects this customer actually has a unit in, so it can never list a project
        // they cannot see, and never miss one they can
        data.projectFilters = new List<PropertyOption>();
        Set<String> listed = new Set<String>();
        for (MyAccountCard card : data.accounts) {
            if (String.isNotBlank(card.filterValue) && listed.add(card.filterValue)) {
                data.projectFilters.add(buildOption(card.projectName, card.filterValue));
            }
        }
    
        return data;
    }
    
    /**
     * The account of one of the customer's units (the id is the unit's, as on the card): exactly what the mobile app
     * shows for it (API_MyAccountsDetails) - the booking's own totals, "Percentage Paid" = paid / billed to two decimals,
     * and My Payables per SAP transaction type (payablesOf). User, 2026-12-24: "whatever we are showing on mobile app,
     * same we need to show on Portal". The Account Summary PDF (Download) keeps its own rules, so it can differ.
     * Not cacheable: the figures change with every payment, and are asked for only when a card is opened.
     */
    @AuraEnabled
    public static MyAccountDetails getMyAccountDetails(String accountId) {
        Opportunity booking = bookingOfMyUnit(accountId);
        if (booking == null) {
            throw buildAuraException(PROPERTY_NOT_YOURS);
        }
        String currencyCode = booking.CurrencyIsoCode;

        MyAccountDetails details = new MyAccountDetails();
        details.id = booking.Unit__c;
        details.projectName = projectNameOf(booking.Unit__r);
        details.unitNumber = booking.Unit__r.Unit_Name_Code__c;

        // The app's figures, field for field; a blank total shows as 0, as the app writes it
        AccountSummary summary = new AccountSummary();
        summary.purchasedPrice = money(orZero(booking.Total_Amount_Including_Tax__c), currencyCode, 0);
        summary.totalValueBilled = money(orZero(booking.Total_Value_Billed__c), currencyCode, 0);
        summary.totalAmountPaid = money(orZero(booking.Total_Amount_Paid__c), currencyCode, 0);
        summary.totalAmountDue = money(orZero(booking.Total_Amount_Due__c), currencyCode, 0);
        summary.percentagePaid = percentPaid(booking.Total_Amount_Paid__c, booking.Total_Value_Billed__c);
        // No source for the customization cost at the moment (its Opportunity field was removed), so it is 0
        summary.customisationCharges = money(0, currencyCode, 0);
        summary.totalInterestAccumulated = money(orZero(booking.Total_Interest_Accumulated__c), currencyCode, 0);
        summary.totalPayable = money(orZero(booking.Total_Payable__c), currencyCode, 0);
        details.accountSummary = summary;

        // The charges of this unit's own booking only: a customer with several units sees each unit's own figures
        details.payables = payablesOf(booking, currencyCode);
        return details;
    }

    // The app's "Percentage Paid": paid / billed x 100 to two decimals, 0 while nothing is billed
    private static String percentPaid(Decimal amountPaid, Decimal valueBilled) {
        Decimal percentage = 0;
        if (valueBilled != null && valueBilled != 0 && amountPaid != null) {
            percentage = (amountPaid / valueBilled) * 100;
        }
        return percentage.setScale(2, RoundingMode.HALF_UP).toPlainString() + '%';
    }

    public class AccountSummaryFile {
        @AuraEnabled public String fileName;
        @AuraEnabled public String base64Data;
    }

    private static final String SUMMARY_NOT_AVAILABLE = 'The account summary could not be prepared right now. Please try again in a moment.';

    /**
     * The Account Summary PDF of one of the customer's units: the statement the mobile app hands out (Visualforce
     * page AccountSummaryPdf, which itself renders only for the signed-in customer's own account). Asked for when
     * Download is clicked rather than with the figures, because rendering a PDF takes a moment.
     */
    @AuraEnabled
    public static AccountSummaryFile getMyAccountSummaryPdf(String unitId) {
        Opportunity booking = bookingOfMyUnit(unitId);
        if (booking == null) {
            throw buildAuraException(PROPERTY_NOT_YOURS);
        }
        Blob pdf;
        try {
            PageReference statement = Page.AccountSummaryPdf;
            statement.getParameters().put('opportunityId', String.valueOf(booking.Id));
            pdf = Test.isRunningTest() ? Blob.valueOf('Test PDF') : statement.getContentAsPDF();
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'CustomerPortalController.getMyAccountSummaryPdf: ' + e.getMessage());
            throw buildAuraException(SUMMARY_NOT_AVAILABLE);
        }
        String unitName = String.isBlank(booking.Unit__r.Unit_Name_Code__c) ? 'Unit' : booking.Unit__r.Unit_Name_Code__c;
        AccountSummaryFile file = new AccountSummaryFile();
        file.fileName = 'Account Summary - ' + unitName.replaceAll('[\\\\/:*?"<>|]', '-') + '.pdf';
        file.base64Data = EncodingUtil.base64Encode(pdf);
        return file;
    }


    /**
     * One card per unit this customer has bought: the project it belongs to, the unit's own code, and the
     * project's photographs. Everything comes from the customer's own opportunities, so a customer only ever
     * sees their own units, and a project with no photographs yet still gets a card.
     */
    private static List<MyAccountCard> buildMyAccountCards() {
        List<MyAccountCard> cards = new List<MyAccountCard>();
        Id accountId = getCurrentAccountId();
        if (accountId == null) {
            return cards;
        }
        Set<Id> unitIds = new Set<Id>();
        for (Opportunity booking : [
            SELECT Unit__c FROM Opportunity
            WHERE AccountId = :accountId AND Unit__c != null WITH SYSTEM_MODE LIMIT 200
        ]) {
            unitIds.add(booking.Unit__c);
        }
        if (unitIds.isEmpty()) {
            return cards;
        }
        List<Unit__c> units = [
            SELECT Id, Unit_Name_Code__c, Floor__r.Block__r.Project__c
            FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE ORDER BY Unit_Name_Code__c
        ];
        // The projects are read in their own query: the card carousel needs more of a project than a unit's
        // lookup carries, and the photographs of every project on this page are asked for once between them
        Set<Id> projectIds = new Set<Id>();
        for (Unit__c unit : units) {
            Id projectId = projectIdOf(unit);
            if (projectId != null) {
                projectIds.add(projectId);
            }
        }
        Map<Id, Project__c> projects = new Map<Id, Project__c>([
            SELECT Id, Name, Project_Type__c, Project_Location__c
            FROM Project__c WHERE Id IN :projectIds WITH SYSTEM_MODE ORDER BY Name
        ]);
        Map<Id, List<String>> photosByProject = projectPhotos(projects.values());

        for (Unit__c unit : units) {
            Project__c project = projects.get(projectIdOf(unit));
            List<String> photos = project == null ? null : photosByProject.get(project.Id);
            cards.add(buildAccountCard(
                String.valueOf(unit.Id),
                project == null ? '' : project.Name,
                unit.Unit_Name_Code__c,
                project == null ? '' : String.valueOf(project.Id),
                photos == null ? new List<String>() : photos
            ));
        }
        return cards;
    }

    /** The project a unit sits in, through its floor and block. */
    private static Id projectIdOf(Unit__c unit) {
        return unit.Floor__r == null || unit.Floor__r.Block__r == null ? null : unit.Floor__r.Block__r.Project__c;
    }

    /** The photographs of each project, at an address a browser can open without a Microsoft sign-in. */
    private static Map<Id, List<String>> projectPhotos(List<Project__c> projects) {
        Map<Id, List<String>> byProject = new Map<Id, List<String>>();
        if (projects == null || projects.isEmpty()) {
            return byProject;
        }
        List<partnerWebPortalMarketingController.ProjectCard> cards =
            partnerWebPortalMarketingController.cardsFor(projects);
        Map<Id, String> photoUrls = photoUrlsOf(cards);
        for (partnerWebPortalMarketingController.ProjectCard card : cards) {
            List<String> urls = new List<String>();
            for (partnerWebPortalMarketingController.MediaFile file : card.images) {
                String url = photoUrls.get(file.id);
                if (String.isNotBlank(url)) {
                    urls.add(url);
                }
            }
            byProject.put(card.id, urls);
        }
        return byProject;
    }
    
    private static MyAccountCard buildAccountCard(String id, String projectName, String unitNumber, String filterValue, List<String> imageUrls) {
        MyAccountCard card = new MyAccountCard();
        card.id = id;
        card.projectName = projectName;
        card.unitNumber = unitNumber;
        card.filterValue = filterValue;
    
        card.images = new List<AccountImage>();
        Integer order = 1;
        for (String url : imageUrls) {
            AccountImage img = new AccountImage();
            img.url = url;
            img.displayOrder = order;
            card.images.add(img);
            order++;
        }
    
        return card;
    }
    
    /**
     * My Payables as the mobile app counts them (API_MyAccountsDetails): one line per SAP transaction type of this
     * booking's non-reversed receipts, their amounts added up whatever the document type, in the first receipt's
     * currency. The heading, Total Invoiced and Total Paid all show that sum; invoiced is dated the booking's SPA
     * signing, paid the latest receipt. Sorted by type, as the app sorts them.
     */
    private static List<PayableItem> payablesOf(Opportunity booking, String fallbackCurrency) {
        Map<String, PayableSum> byKey = new Map<String, PayableSum>();
        for (SAP_Receipt__c receipt : [
            SELECT Id, Amount__c, Transaction_Type__c, Transaction_Date__c, CurrencyIsoCode, Opportunity__r.SPA_Signed_Date__c
            FROM SAP_Receipt__c
            WHERE Customer__c = :booking.AccountId AND Reversed__c = false AND Opportunity__c = :booking.Id
            WITH SYSTEM_MODE
            ORDER BY Transaction_Date__c ASC NULLS FIRST, Id ASC
        ]) {
            String label = String.isBlank(receipt.Transaction_Type__c) ? 'Other' : receipt.Transaction_Type__c.trim();
            String key = label.toLowerCase();
            PayableSum sum = byKey.get(key);
            if (sum == null) {
                sum = new PayableSum();
                sum.label = label;
                sum.currencyCode = String.isNotBlank(receipt.CurrencyIsoCode) ? receipt.CurrencyIsoCode : fallbackCurrency;
                byKey.put(key, sum);
            }
            sum.amount += orZero(receipt.Amount__c);
            Date spaSigned = receipt.Opportunity__r == null ? null : dateOf(receipt.Opportunity__r.get('SPA_Signed_Date__c'));
            if (sum.invoicedOn == null && spaSigned != null) {
                sum.invoicedOn = spaSigned;
            }
            Date paidOn = dateOf(receipt.get('Transaction_Date__c'));
            if (paidOn != null && (sum.paidOn == null || paidOn > sum.paidOn)) {
                sum.paidOn = paidOn;
            }
        }

        List<String> keys = new List<String>(byKey.keySet());
        keys.sort();
        List<PayableItem> payables = new List<PayableItem>();
        for (String key : keys) {
            PayableSum sum = byKey.get(key);
            String slug = key.replaceAll('[^a-z0-9]+', '_').replaceAll('^_+|_+$', '');
            PayableItem item = new PayableItem();
            item.id = String.isBlank(slug) ? 'payable_' + payables.size() : slug;
            item.type = sum.label;
            item.amount = money(sum.amount, sum.currencyCode, 0);
            item.totalInvoiced = withDate(item.amount, sum.invoicedOn);
            item.totalPaid = withDate(item.amount, sum.paidOn);
            payables.add(item);
        }
        return payables;
    }

    private class PayableSum {
        String label;
        String currencyCode;
        Decimal amount = 0;
        Date invoicedOn;
        Date paidOn;
    }

    // A Date from a Date or Date/Time field
    private static Date dateOf(Object value) {
        if (value == null) {
            return null;
        }
        return value instanceof Datetime ? ((Datetime) value).date() : (Date) value;
    }

    // "LKR 10,500 , 24/05/2026" as the Figma writes it; the amount alone when there is no date
    private static String withDate(String amount, Date onDate) {
        return onDate == null ? amount : amount + ' , ' + fmtDate(onDate);
    }


    public class VisitImage {
        @AuraEnabled public String url;
        @AuraEnabled public Integer displayOrder;
    }

    public class Visit {
        @AuraEnabled public String id;
        @AuraEnabled public String projectId;
        @AuraEnabled public String projectName;
        @AuraEnabled public String address;             
        @AuraEnabled public String correspondenceAddress;  
        @AuraEnabled public String location;
        @AuraEnabled public String propertyType;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public String customerId;
        // The booking's record id: what a follow-up visit is tagged with. Not shown.
        @AuraEnabled public String bookingId;
        // The Sales Order No. SAP gave the booking, as the mobile app shows it
        @AuraEnabled public String salesOrderNo;
        @AuraEnabled public String visitDate;
        @AuraEnabled public String visitTime;
        @AuraEnabled public String completedDate;
        @AuraEnabled public String completedTime;
        @AuraEnabled public String cancelledDate;
        @AuraEnabled public String cancelledTime;
        @AuraEnabled public String crmHandoverPerson;
        @AuraEnabled public String comments;
        @AuraEnabled public List<VisitImage> images;
        @AuraEnabled public String status; 
    }

    public class FeedbackQuestion {
        @AuraEnabled public String id;
        @AuraEnabled public Integer questionNumber;
        @AuraEnabled public String text;
    }

    // Visit Status values the three tabs use
    @TestVisible private static final String VISIT_COMPLETED = 'Completed';
    @TestVisible private static final String VISIT_CANCELLED = 'Cancelled';
    @TestVisible private static final String VISIT_UPCOMING = 'Upcoming';
    private static final String VISIT_NOT_YOURS = 'We could not find this visit on your account. Please refresh the page and try again.';
    private static final String SCHEDULE_NOT_YOURS = 'Please choose one of your own properties and units.';
    private static final String SCHEDULE_PAST = 'Please choose a date and time in the future.';

    // A project this customer may ask for a visit to, with the units they hold there. The unit's value is the
    // opportunity it was bought on, which is what the visit is tagged with.
    public class ScheduleProject {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public List<PropertyOption> units = new List<PropertyOption>();
    }

    public class MyVisitsPageData {
        @AuraEnabled public String pageTitle;
        @AuraEnabled public String description;
        @AuraEnabled public List<Visit> upcomingVisits;
        @AuraEnabled public List<Visit> completedVisits;
        @AuraEnabled public List<Visit> incompleteVisits;
        @AuraEnabled public List<ScheduleProject> scheduleProjects;
        @AuraEnabled public List<PropertyOption> visitTypeOptions;
        @AuraEnabled public List<PropertyOption> purposeOptions;
        @AuraEnabled public List<PropertyOption> rescheduleReasons;
        @AuraEnabled public List<FeedbackQuestion> feedbackQuestions;
    }

    public class VisitActionResponse {
        @AuraEnabled public Boolean success;
        @AuraEnabled public String title;
        @AuraEnabled public String message;
        @AuraEnabled public String visitId;
    }

    private static AuraHandledException buildAuraException(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }

    @AuraEnabled(cacheable=true)
    public static MyVisitsPageData getMyVisitsPageData() {
        try {
            MyVisitsPageData data = new MyVisitsPageData();

            data.pageTitle = 'Visits for Handover';
            data.description = 'Schedule and manage your site visits effortlessly with John Keells Properties. '
                + 'Stay updated on your visit appointments, access location details, and receive reminders for '
                + 'upcoming visits. Our team is dedicated to providing you with a smooth and informative site '
                + 'visit experience. For any questions or additional assistance, please don\u2019t hesitate to '
                + 'contact our support team.';

            // This customer's own visits, split by the Visit Status
            Id accountId = getCurrentAccountId();
            data.upcomingVisits = new List<Visit>();
            data.completedVisits = new List<Visit>();
            data.incompleteVisits = new List<Visit>();
            List<Visit__c> visitRecords = visitsOf(accountId);
            // The project photos and the unit types the Projects page shows, so a visit card carries the same
            Map<Id, List<VisitImage>> photosByProject = visitPhotosOf(visitRecords);
            Map<Id, String> typesByProject = visitUnitTypesOf(visitRecords);
            for (Visit__c record : visitRecords) {
                Visit card = visitCardOf(record);
                if (record.Project__c != null && photosByProject.containsKey(record.Project__c)) {
                    card.images = photosByProject.get(record.Project__c);
                }
                // The visit is for one specific unit, so the card shows that unit's type. Only a visit with no
                // unit at all falls back to the types the project offers.
                String unitType = unitTypeOf(record);
                if (String.isNotBlank(unitType)) {
                    card.propertyType = unitType;
                } else if (record.Project__c != null) {
                    card.propertyType = typesByProject.get(record.Project__c);
                }
                if (VISIT_COMPLETED.equals(record.Status__c)) {
                    data.completedVisits.add(card);
                } else if (VISIT_CANCELLED.equals(record.Status__c)) {
                    data.incompleteVisits.add(card);
                } else {
                    data.upcomingVisits.add(card);
                }
            }

            // Schedule a Visit: the projects this customer has bought in, the units they hold in each of them, and
            // the Visit Type picklist
            data.scheduleProjects = schedulableProjectsOf(accountId);
            data.visitTypeOptions = picklistOptions(Visit__c.Visit_Type__c);
            // Follow Up Visit asks for the Purpose of Visit instead of the type
            data.purposeOptions = picklistOptions(Visit__c.Purpose_Of_Visit__c);

            data.rescheduleReasons = new List<PropertyOption>{
                buildOption('Personal Reasons', 'Personal Reasons'),
                buildOption('Travel', 'Travel'),
                buildOption('Schedule Conflict', 'Schedule Conflict'),
                buildOption('Emergency', 'Emergency'),
                buildOption('Others', 'Others')
            };

            data.feedbackQuestions = buildFeedbackQuestions();

            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load your visits: ' + e.getMessage());
        }
    }

    // projectId is one of the customer's projects and opportunityId the unit they picked in it (the unit list holds
    // the opportunity the unit was bought on)
    @AuraEnabled
    public static VisitActionResponse scheduleVisit(String projectId, String opportunityId, String visitDate, String visitTime, String visitType, String visitDetails, String followUpOfVisitId, String purposeOfVisit) {
        // The Schedule popup asks for a visit type, the Follow Up popup for a purpose of visit
        if (String.isBlank(projectId) || String.isBlank(opportunityId) || String.isBlank(visitDate)
            || String.isBlank(visitTime) || (String.isBlank(visitType) && String.isBlank(purposeOfVisit))) {
            throw buildAuraException('Property, unit, date, time and visit type are required.');
        }

        Id accountId = getCurrentAccountId();
        Opportunity booking = bookingOf(accountId, projectId, opportunityId);
        if (booking == null) {
            throw buildAuraException(SCHEDULE_NOT_YOURS);
        }

        Date day;
        Time moment;
        try {
            day = Date.valueOf(visitDate);
            moment = visitTimeOf(visitTime);
        } catch (Exception e) {
            throw buildAuraException('Please choose a valid date and time.');
        }
        if (day == null || moment == null || Datetime.newInstance(day, moment) <= System.now()) {
            throw buildAuraException(SCHEDULE_PAST);
        }

        try {
            Visit__c visit = new Visit__c(
                Account__c = accountId,
                Opportunity__c = booking.Id,
                Project__c = booking.Project__c,
                Unit__c = booking.Unit__c,
                Visit_Date__c = day,
                Visit_Time__c = moment,
                Visit_Type__c = visitType,
                Status__c = VISIT_UPCOMING
            );
            if (String.isNotBlank(purposeOfVisit)) {
                visit.Purpose_Of_Visit__c = purposeOfVisit;
            }
            if (String.isNotBlank(visitDetails)) {
                visit.Visit_Description__c = visitDetails.trim();
            }
            // Booked from a visit the customer already had: the new one points back at it and keeps its type
            if (String.isNotBlank(followUpOfVisitId)) {
                Visit__c came_from = customerVisitOf(followUpOfVisitId);
                if (came_from != null) {
                    visit.Follow_Up_of_Visit__c = came_from.Id;
                    if (String.isBlank(visit.Visit_Type__c)) {
                        visit.Visit_Type__c = came_from.Visit_Type__c;
                    }
                }
            }
            Database.insert(visit, AccessLevel.SYSTEM_MODE);

            String unitName = booking.Unit__r == null ? null : booking.Unit__r.Unit_Name_Code__c;
            String property = booking.Project__r.Name + (String.isBlank(unitName) ? '' : ' (' + unitName + ')');
            VisitActionResponse response = new VisitActionResponse();
            response.success = true;
            response.title = 'Your visit has been scheduled!';
            response.message = 'Your visit to ' + property + ' has been scheduled for '
                + visitWhenText(day, moment) + '. We look forward to showing you the '
                + 'property. If you have any questions or need further assistance, please don\u2019t hesitate to '
                + 'contact us.';
            response.visitId = visit.Id;
            return response;
        } catch (AuraHandledException refusal) {
            // Already a message meant for the customer: it goes up as it is
            throw refusal;
        } catch (Exception e) {
            throw buildAuraException('Unable to schedule the visit: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static VisitActionResponse rescheduleVisit(String visitId, String property, String visitDate, String visitTime, String reason, String visitDetails) {
        if (String.isBlank(visitId) || String.isBlank(visitDate) || String.isBlank(visitTime) || String.isBlank(reason)) {
            throw buildAuraException('Visit, date, time and reason are required.');
        }

        try {
            Visit__c visit = customerVisitOf(visitId);
            if (visit == null) {
                throw buildAuraException(VISIT_NOT_YOURS);
            }
            if (VISIT_COMPLETED.equals(visit.Status__c) || VISIT_CANCELLED.equals(visit.Status__c)) {
                throw buildAuraException('This visit is already ' + visit.Status__c.toLowerCase() + ', so it cannot be rescheduled.');
            }

            Date day = Date.valueOf(visitDate);
            Time moment = visitTimeOf(visitTime);
            if (day == null || moment == null || Datetime.newInstance(day, moment) <= System.now()) {
                throw buildAuraException(SCHEDULE_PAST);
            }
            visit.Visit_Date__c = day;
            visit.Visit_Time__c = moment;
            visit.Reason_of_Reschedule__c = reason;
            if (String.isNotBlank(visitDetails)) {
                visit.Visit_Description__c = visitDetails.trim();
            }
            Database.update(visit, AccessLevel.SYSTEM_MODE);

            VisitActionResponse response = new VisitActionResponse();
            response.success = true;
            response.title = 'Your visit has been rescheduled!';
            // The new date and time as Figma writes them ("28/12/2026 at 02:30 PM"), not as the date and time
            // pickers send them ("2026-12-28", "14:30")
            response.message = 'Your visit to ' + property + ' has been rescheduled to '
                + visitWhenText(day, moment) + '. We look forward to showing you the property on the new date. '
                + 'If you have any questions or need further assistance, please don\u2019t hesitate to '
                + 'contact us.';
            response.visitId = visitId;
            return response;
        } catch (AuraHandledException refusal) {
            // Already a message meant for the customer: it goes up as it is
            throw refusal;
        } catch (Exception e) {
            throw buildAuraException('Unable to reschedule the visit: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static VisitActionResponse cancelVisit(String visitId, String projectName, String cancellationReason) {
        if (String.isBlank(visitId) || String.isBlank(cancellationReason)) {
            throw buildAuraException('Visit and cancellation reason are required.');
        }

        try {
            Visit__c visit = customerVisitOf(visitId);
            if (visit == null) {
                throw buildAuraException(VISIT_NOT_YOURS);
            }
            if (VISIT_COMPLETED.equals(visit.Status__c)) {
                throw buildAuraException('This visit is already completed, so it cannot be cancelled.');
            }
            if (VISIT_CANCELLED.equals(visit.Status__c)) {
                throw buildAuraException('This visit is already cancelled.');
            }

            visit.Status__c = VISIT_CANCELLED;
            visit.Reason_of_Cancellation__c = cancellationReason.trim();
            visit.Cancelled_At_Date_Time__c = System.now();
            Database.update(visit, AccessLevel.SYSTEM_MODE);

            VisitActionResponse response = new VisitActionResponse();
            response.success = true;
            response.title = 'Your visit has been cancelled!';
            response.message = 'Your visit to ' + projectName + ' has been cancelled. We apologize if '
                + 'any inconvenience caused. If you have any questions or need further assistance, please '
                + 'don\u2019t hesitate to contact us.';
            response.visitId = visitId;
            return response;
        } catch (AuraHandledException refusal) {
            // Already a message meant for the customer: it goes up as it is
            throw refusal;
        } catch (Exception e) {
            throw buildAuraException('Unable to cancel the visit: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static VisitActionResponse submitVisitFeedback(String visitId, Integer rating1, Integer rating2, Integer rating3, Integer rating4, Integer rating5) {
        if (String.isBlank(visitId) || rating1 == null || rating2 == null || rating3 == null || rating4 == null || rating5 == null) {
            throw buildAuraException('Visit and all five ratings are required.');
        }

        try {
            // insert new Visit_Feedback__c(
            //     Visit__c = visitId,
            //     Rating_1__c = rating1,
            //     Rating_2__c = rating2,
            //     Rating_3__c = rating3,
            //     Rating_4__c = rating4,
            //     Rating_5__c = rating5
            // );

            VisitActionResponse response = new VisitActionResponse();
            response.success = true;
            response.title = 'Thanks for your Feedback!';
            response.message = 'Thank you for sharing your feedback with John Keells Properties. Your input '
                + 'helps us enhance our services to better meet your needs. We appreciate your valuable '
                + 'contribution!';
            response.visitId = visitId;
            return response;
        } catch (Exception e) {
            throw buildAuraException('Unable to submit your feedback: ' + e.getMessage());
        }
    }

    private static List<FeedbackQuestion> buildFeedbackQuestions() {
        List<FeedbackQuestion> questions = new List<FeedbackQuestion>();

        questions.add(buildFeedbackQuestion('q1', 1, 'How would you rate the overall condition and appearance of the property?'));
        questions.add(buildFeedbackQuestion('q2', 2, 'Did the property meet your expectations based on the listing?'));
        questions.add(buildFeedbackQuestion('q3', 3, 'Were you satisfied with the location and neighborhood?'));
        questions.add(buildFeedbackQuestion('q4', 4, 'Were your questions and concerns addressed adequately during the visit?'));
        questions.add(buildFeedbackQuestion('q5', 5, 'How likely are you to consider this property further or recommend it to others based on your visit experience?'));

        return questions;
    }

    private static FeedbackQuestion buildFeedbackQuestion(String id, Integer questionNumber, String text) {
        FeedbackQuestion q = new FeedbackQuestion();
        q.id = id;
        q.questionNumber = questionNumber;
        q.text = text;
        return q;
    }

    // The projects this customer has bought in, each with the units they hold there. A unit's value is the
    // opportunity it was bought on; a booking without a unit is listed under the opportunity's own name.
    private static List<ScheduleProject> schedulableProjectsOf(Id accountId) {
        List<ScheduleProject> projects = new List<ScheduleProject>();
        if (accountId == null) {
            return projects;
        }
        Map<Id, ScheduleProject> byProject = new Map<Id, ScheduleProject>();
        for (Opportunity booking : [
            SELECT Id, Name, Project__c, Project__r.Name, Unit__c, Unit__r.Unit_Name_Code__c
            FROM Opportunity
            WHERE AccountId = :accountId AND Project__c != null
            WITH SYSTEM_MODE
            ORDER BY Project__r.Name ASC NULLS LAST, Unit__r.Unit_Name_Code__c ASC NULLS LAST, Name ASC
            LIMIT 500
        ]) {
            ScheduleProject project = byProject.get(booking.Project__c);
            if (project == null) {
                project = new ScheduleProject();
                project.id = booking.Project__c;
                project.name = booking.Project__r.Name;
                byProject.put(booking.Project__c, project);
                projects.add(project);
            }
            String unitName = booking.Unit__r == null ? null : booking.Unit__r.Unit_Name_Code__c;
            project.units.add(buildOption(String.isNotBlank(unitName) ? unitName : booking.Name, booking.Id));
        }
        return projects;
    }

    // The opportunity behind the unit the customer picked; null when it is not theirs or not on that project
    private static Opportunity bookingOf(Id accountId, String projectId, String opportunityId) {
        if (accountId == null) {
            return null;
        }
        Id projectKey;
        Id opportunityKey;
        try {
            projectKey = Id.valueOf(projectId);
            opportunityKey = Id.valueOf(opportunityId);
        } catch (Exception e) {
            return null;
        }
        List<Opportunity> found = [
            SELECT Id, Name, Project__c, Project__r.Name, Unit__c, Unit__r.Unit_Name_Code__c
            FROM Opportunity
            WHERE Id = :opportunityKey AND AccountId = :accountId AND Project__c = :projectKey
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // The active values of a picklist, as the portal's dropdowns take them
    private static List<PropertyOption> picklistOptions(Schema.SObjectField field) {
        List<PropertyOption> options = new List<PropertyOption>();
        for (Schema.PicklistEntry entry : field.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                options.add(buildOption(entry.getLabel(), entry.getValue()));
            }
        }
        return options;
    }

    // The visit of this customer with that Id; null when it is not theirs (the portal never touches anyone else's)
    private static Visit__c customerVisitOf(String visitId) {
        Id accountId = getCurrentAccountId();
        if (accountId == null || String.isBlank(visitId)) {
            return null;
        }
        Id recordId;
        try {
            recordId = Id.valueOf(visitId);
        } catch (Exception e) {
            return null;
        }
        List<Visit__c> found = [
            SELECT Id, Status__c, Visit_Date__c, Visit_Time__c, Visit_Type__c, Reason_of_Reschedule__c,
                Reason_of_Cancellation__c, Visit_Description__c, Cancelled_At_Date_Time__c
            FROM Visit__c
            WHERE Id = :recordId
                AND (Account__c = :accountId
                    OR Opportunity__r.AccountId = :accountId
                    OR Contact__r.AccountId = :accountId
                    OR Channel_Partner__c = :accountId)
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // "14:30" or "14:30:00" from the time picker
    private static Time visitTimeOf(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        List<String> parts = value.split(':');
        Integer hour = Integer.valueOf(parts[0].trim());
        Integer minute = parts.size() > 1 ? Integer.valueOf(parts[1].trim()) : 0;
        return Time.newInstance(hour, minute, 0, 0);
    }

    // The type of the unit this visit is for: the visit's own unit first, then the unit of the booking it is on
    private static String unitTypeOf(Visit__c record) {
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Type__c)) {
            return record.Unit__r.Unit_Type__c;
        }
        if (record.Opportunity__r != null && record.Opportunity__r.Unit__r != null) {
            return record.Opportunity__r.Unit__r.Unit_Type__c;
        }
        return null;
    }

    // The unit types of each project these visits are on, written as the Projects page writes them ("2 & 3.5 BR")
    private static Map<Id, String> visitUnitTypesOf(List<Visit__c> records) {
        Map<Id, String> types = new Map<Id, String>();
        Set<Id> projectIds = new Set<Id>();
        for (Visit__c record : records) {
            if (record.Project__c != null) {
                projectIds.add(record.Project__c);
            }
        }
        if (projectIds.isEmpty()) {
            return types;
        }
        Map<Id, List<String>> byProject = new Map<Id, List<String>>();
        for (Project_Configuration__c config : [
            SELECT Project__c, toLabel(Unit_Type__c)
            FROM Project_Configuration__c
            WHERE Project__c IN :projectIds AND Unit_Type__c != null
            WITH SYSTEM_MODE
            ORDER BY Unit_Type__c ASC NULLS LAST
        ]) {
            if (!byProject.containsKey(config.Project__c)) {
                byProject.put(config.Project__c, new List<String>());
            }
            byProject.get(config.Project__c).add(config.Unit_Type__c);
        }
        for (Id projectId : byProject.keySet()) {
            types.put(projectId, joinUnitTypes(byProject.get(projectId)));
        }
        return types;
    }

    // "2 BR" alone, "2 & 3.5 BR" when every type ends the same way, else "2 BR, Studio & Penthouse"
    @TestVisible
    private static String joinUnitTypes(List<String> values) {
        List<String> names = new List<String>();
        Set<String> seen = new Set<String>();
        for (String value : values) {
            String name = trimmedOrBlank(value);
            if (String.isNotBlank(name) && !seen.contains(name)) {
                seen.add(name);
                names.add(name);
            }
        }
        if (names.size() < 2) {
            return names.isEmpty() ? '' : names[0];
        }
        // "2 BR" and "3.5 BR" share the "BR": the cell then reads "2 & 3.5 BR"
        String suffix = null;
        List<String> heads = new List<String>();
        Boolean sameSuffix = true;
        for (String name : names) {
            Integer space = name.indexOf(' ');
            String head = space < 0 ? null : name.substring(0, space);
            String tail = space < 0 ? null : name.substring(space + 1).trim();
            if (head == null || String.isBlank(tail) || (suffix != null && tail != suffix)) {
                sameSuffix = false;
                break;
            }
            suffix = tail;
            heads.add(head);
        }
        List<String> shown = sameSuffix ? heads : names;
        List<String> leading = new List<String>();
        for (Integer i = 0; i < shown.size() - 1; i++) {
            leading.add(shown[i]);
        }
        String text = String.join(leading, ', ') + ' & ' + shown[shown.size() - 1];
        return sameSuffix ? text + ' ' + suffix : text;
    }

    // The photos of each project these visits are on, from the project's "Project Images" folder (the same source as
    // the Projects page)
    private static Map<Id, List<VisitImage>> visitPhotosOf(List<Visit__c> records) {
        Map<Id, List<VisitImage>> photos = new Map<Id, List<VisitImage>>();
        Set<Id> projectIds = new Set<Id>();
        for (Visit__c record : records) {
            if (record.Project__c != null) {
                projectIds.add(record.Project__c);
            }
        }
        if (projectIds.isEmpty()) {
            return photos;
        }
        List<Project__c> projects = [
            SELECT Id, Name, Project_Location__c FROM Project__c WHERE Id IN :projectIds WITH SYSTEM_MODE
        ];
        List<partnerWebPortalMarketingController.ProjectCard> cards =
            partnerWebPortalMarketingController.cardsFor(projects);
        Map<Id, String> photoUrls = photoUrlsOf(cards);
        for (partnerWebPortalMarketingController.ProjectCard card : cards) {
            List<VisitImage> images = new List<VisitImage>();
            Integer order = 1;
            for (partnerWebPortalMarketingController.MediaFile file : card.images) {
                VisitImage image = new VisitImage();
                image.url = photoUrls.get(file.id);
                image.displayOrder = order++;
                images.add(image);
            }
            photos.put(card.id, images);
        }
        return photos;
    }

    // The customer's visits: the ones on their own bookings, on their contacts, or raised against the account itself
    private static List<Visit__c> visitsOf(Id accountId) {
        if (accountId == null) {
            return new List<Visit__c>();
        }
        return [
            SELECT Id, Name, Status__c, Visit_Date__c, Visit_Time__c, Completed_At_Date_Time__c,
                Cancelled_At_Date_Time__c, Reason_of_Reschedule__c, Reason_of_Cancellation__c,
                Remarks__c, Visit_Description__c,
                Project__c, Project__r.Name,
                Project__r.Project_Location__Street__s, Project__r.Project_Location__City__s,
                Project__r.Project_Location__StateCode__s, Project__r.Project_Location__PostalCode__s,
                Project__r.Project_Location__CountryCode__s,
                Unit__c, toLabel(Unit__r.Unit_Type__c),
                Opportunity__c, Opportunity__r.Name, Opportunity__r.AccountId, Opportunity__r.Account.Name,
                Opportunity__r.Unit__c, Opportunity__r.Unit__r.Unit_Name_Code__c,
                toLabel(Opportunity__r.Unit__r.Unit_Type__c),
                Opportunity__r.CS_Member__r.FirstName, Opportunity__r.CS_Member__r.LastName,
                Opportunity__r.CS_Member__r.Name, Opportunity__r.SAP_Sales_Order_No__c,
                Opportunity__r.Account.SAP_Customer_Code__c, Account__r.SAP_Customer_Code__c,
                Opportunity__r.Owner.FirstName, Opportunity__r.Owner.LastName, Opportunity__r.Owner.Name,
                Opportunity__r.Owner.IsActive
            FROM Visit__c
            WHERE Account__c = :accountId
                OR Opportunity__r.AccountId = :accountId
                OR Contact__r.AccountId = :accountId
                OR Channel_Partner__c = :accountId
            WITH SYSTEM_MODE
            ORDER BY Visit_Date__c DESC NULLS LAST, CreatedDate DESC
            LIMIT 200
        ];
    }

    // One card of the My Visits page, from a Visit record
    private static Visit visitCardOf(Visit__c record) {
        Visit card = new Visit();
        card.id = record.Id;
        card.status = record.Status__c;
        card.projectId = record.Project__c == null ? null : String.valueOf(record.Project__c);
        card.projectName = record.Project__r == null ? '' : record.Project__r.Name;
        card.address = record.Project__r == null ? '' : joinNonBlank(new List<String>{
            withoutTrailingComma(record.Project__r.Project_Location__Street__s),
            withoutTrailingComma(record.Project__r.Project_Location__City__s),
            withoutTrailingComma(record.Project__r.Project_Location__StateCode__s),
            withoutTrailingComma(record.Project__r.Project_Location__PostalCode__s),
            withoutTrailingComma(record.Project__r.Project_Location__CountryCode__s)
        });
        card.correspondenceAddress = card.address;
        card.location = record.Project__r == null ? '' : record.Project__r.Project_Location__City__s;
        card.bookingId = record.Opportunity__c == null ? '' : String.valueOf(record.Opportunity__c);
        // The SAP numbers, as the mobile app shows them: the booking's Sales Order No. and the customer's SAP code.
        // Blank (the page shows "-") until SAP has sent them; never a Salesforce record id.
        card.salesOrderNo = record.Opportunity__r == null ? '' : trimmedOrBlank(record.Opportunity__r.SAP_Sales_Order_No__c);
        String customerCode = record.Opportunity__r == null || record.Opportunity__r.Account == null
            ? null : record.Opportunity__r.Account.SAP_Customer_Code__c;
        if (String.isBlank(customerCode) && record.Account__r != null) {
            customerCode = record.Account__r.SAP_Customer_Code__c;
        }
        card.customerId = trimmedOrBlank(customerCode);
        card.unitNumber = record.Opportunity__r == null || record.Opportunity__r.Unit__r == null
            ? '' : record.Opportunity__r.Unit__r.Unit_Name_Code__c;
        // The booking's CS Member (CRM); a booking with no CS Member yet shows the JKP user who owns the booking
        if (record.Opportunity__r != null) {
            User crmUser = record.Opportunity__r.CS_Member__r;
            if (crmUser == null && record.Opportunity__r.Owner != null && record.Opportunity__r.Owner.IsActive == true) {
                crmUser = record.Opportunity__r.Owner;
            }
            if (crmUser != null) {
                // Experience Cloud hides an internal user's Name from portal users, so the two name fields are used
                String crm = (trimmedOrBlank(crmUser.FirstName) + ' ' + trimmedOrBlank(crmUser.LastName)).trim();
                card.crmHandoverPerson = String.isNotBlank(crm) ? crm : crmUser.Name;
            }
        }
        card.visitDate = visitDateText(record.Visit_Date__c);
        card.visitTime = visitTimeText(record.Visit_Time__c);
        if (record.Completed_At_Date_Time__c != null) {
            card.completedDate = visitDateText(record.Completed_At_Date_Time__c.date());
            card.completedTime = record.Completed_At_Date_Time__c.format('h:mm a');
        }
        if (record.Cancelled_At_Date_Time__c != null) {
            card.cancelledDate = visitDateText(record.Cancelled_At_Date_Time__c.date());
            card.cancelledTime = record.Cancelled_At_Date_Time__c.format('h:mm a');
        }
        // "Comments" on a card: a cancelled visit shows why it was cancelled, any other one what was noted on it
        card.comments = VISIT_CANCELLED.equals(record.Status__c)
            ? firstNonBlank(new List<String>{ record.Reason_of_Cancellation__c, record.Reason_of_Reschedule__c })
            : firstNonBlank(new List<String>{ record.Remarks__c, record.Visit_Description__c, record.Reason_of_Reschedule__c });
        card.images = new List<VisitImage>();
        return card;
    }

    // "24/5/2023, Wednesday", as the card shows it
    private static String visitDateText(Date value) {
        if (value == null) {
            return '';
        }
        Datetime moment = Datetime.newInstance(value, Time.newInstance(0, 0, 0, 0));
        return value.day() + '/' + value.month() + '/' + value.year() + ', ' + moment.format('EEEE');
    }

    // "24/07/2024 at 12:00 PM": a visit's date and time in the confirmation pop-ups (Figma p46)
    private static String visitWhenText(Date day, Time moment) {
        return Datetime.newInstance(day, moment).format('dd/MM/yyyy \'at\' hh:mm a');
    }

    private static String visitTimeText(Time value) {
        if (value == null) {
            return '';
        }
        Datetime moment = Datetime.newInstance(Date.today(), value);
        return moment.format('h:mm a');
    }

    private static Visit buildUpcomingVisit() {
        Visit v = buildBaseVisit('VISIT-001');
        v.status = 'Upcoming';
        return v;
    }

    private static Visit buildCompletedVisit() {
        Visit v = buildBaseVisit('VISIT-002');
        v.status = 'Completed';
        v.completedDate = '24/5/2023, Wednesday';
        v.completedTime = '11:00 AM';
        v.comments = '';
        return v;
    }

    private static Visit buildIncompleteVisit() {
        Visit v = buildBaseVisit('VISIT-003');
        v.status = 'Incomplete';
        v.cancelledDate = '24/5/2023, Wednesday';
        v.cancelledTime = '11:00 AM';
        v.comments = '';
        return v;
    }

    private static Visit buildBaseVisit(String id) {
        Visit v = new Visit();
        v.id = id;
        v.projectName = 'JK Kingsland';
        v.address = 'Plot No-15, VIP Colony, Nayapally, Bhubaneswar';
        v.correspondenceAddress = 'John Keells Properties, No 186, Vauxhall Street, Colombo, Sri Lanka.';
        v.location = 'Colombo';
        v.propertyType = '3 & 4 BHK';
        v.unitNumber = '7B-B3-310';
        v.customerId = 'CUST12345';
        v.bookingId = '0090';
        v.visitDate = '24/5/2023, Wednesday';
        v.visitTime = '11:00 AM';
        v.crmHandoverPerson = 'Manoj Desai';

        v.images = new List<VisitImage>();
        List<String> imageUrls = new List<String>{
            'https://images.unsplash.com/photo-1600585154340-be6161a56a0c?w=800',
            'https://images.unsplash.com/photo-1600596542815-ffad4c1539a9?w=800',
            'https://images.unsplash.com/photo-1600607687939-ce8a6c25118c?w=800'
        };
        Integer order = 1;
        for (String url : imageUrls) {
            VisitImage img = new VisitImage();
            img.url = url;
            img.displayOrder = order;
            v.images.add(img);
            order++;
        }

        return v;
    }

    // Support
    @TestVisible private static final String DLP_ISSUE = 'DLP Issue';
    private static final String CASE_ORIGIN = 'Web';
    private static final String CASE_STATUS = 'New';
    @TestVisible private static final String CASE_FIELDS_REQUIRED = 'Choose the property and the issue, enter your unit no. and describe the issue.';
    @TestVisible private static final String CASE_TYPE_NOT_OFFERED = 'Please choose one of the issues listed.';
    // Raised by the team, never by the customer: the portal leaves them out of "Select an issue", as the mobile app's
    // API_SupportTypeOptions does. They stay in the Case Type picklist itself.
    private static final Set<String> TYPES_NOT_FOR_CUSTOMERS = new Set<String>{ 'deed of cancellation', 'sale order cancellation' };
    @TestVisible private static final String CASE_SUBJECT_TOO_LONG = 'The subject can have at most 255 characters.';
    @TestVisible private static final String CASE_DLP_REQUIRED = 'Choose the location, the category and the sub category of the defect.';
    @TestVisible private static final String CASE_DLP_NONE = 'This unit has no defects liability period, so a DLP issue cannot be raised for it.';
    @TestVisible private static final String CASE_DLP_NOT_STARTED = 'The defects liability period of this unit starts on {0}.';
    @TestVisible private static final String CASE_DLP_ENDED = 'The defects liability period of this unit ended on {0}, so a DLP issue can no longer be raised for it.';
    @TestVisible private static final String CASE_NOT_A_CUSTOMER = 'Only customers can raise a service request.';
    @TestVisible private static final String CASE_UNIT_UNKNOWN = 'Enter one of your own unit numbers.';
    @TestVisible private static final String CASE_UNIT_NOT_IN_PROPERTY = 'We could not find unit {0} in {1} among your bookings. Your unit numbers there: {2}.';
    @TestVisible private static final String CASE_NOT_SAVED = 'Your service request could not be raised right now. Please try again.';

    public class SupportIssueOption {
    @AuraEnabled public String label;
    @AuraEnabled public String value;
    @AuraEnabled public Boolean requiresDetails;
}

public class ProjectUnitGroup {
    @AuraEnabled public String project;              // matches a PropertyOption.value from propertyOptions
    @AuraEnabled public List<PropertyOption> units;
}

public class DlpSubCategoryOption {
    @AuraEnabled public String label;
    @AuraEnabled public String value;
}

public class DlpMasterCategoryOption {
    @AuraEnabled public String label;
    @AuraEnabled public String value;
    @AuraEnabled public List<DlpSubCategoryOption> subCategories;
}

public class DlpLocationOption {
    @AuraEnabled public String label;
    @AuraEnabled public String value;
    @AuraEnabled public List<DlpMasterCategoryOption> masterCategories;
}

public class SupportServiceRequest {
    @AuraEnabled public String id;
    @AuraEnabled public String serviceRequestId;
    @AuraEnabled public String subject;
    @AuraEnabled public String description;
    @AuraEnabled public String projectName;
    @AuraEnabled public String propertyName;
    @AuraEnabled public String unitName;
    @AuraEnabled public String type;
    @AuraEnabled public String status;
    @AuraEnabled public String createdDate;
    // BRD QC 18.1: a DLP ticket waiting for the customer's acknowledgement shows "Resolved"
    @AuraEnabled public Boolean canResolve = false;
    @AuraEnabled public Boolean isDlp = false;
}

// The defects liability period of one booking, shown above the table while it is still running
public class DlpPeriod {
    // false for a unit whose DLP has not started yet or is over (the label then says which)
    @AuraEnabled public Boolean running = true;
    @AuraEnabled public String opportunityId;
    @AuraEnabled public String unitName;
    @AuraEnabled public String projectName;
    @AuraEnabled public String startDate;
    @AuraEnabled public String endDate;
    @AuraEnabled public String label;
}

public class SupportPageData {
    @AuraEnabled public String description;
    // every unit of the customer with its DLP (the unit filter, as the mobile app lists them)
    @AuraEnabled public List<DlpPeriod> unitDlps;
    @AuraEnabled public String dlpLabel;
    @AuraEnabled public String dlpStartDate;
    @AuraEnabled public String dlpEndDate;
    // One per booking whose DLP has not ended; the page shows a chip for each
    @AuraEnabled public List<DlpPeriod> dlpPeriods;
    @AuraEnabled public List<SupportServiceRequest> serviceRequests;
    @AuraEnabled public List<PropertyOption> projectFilters;
    @AuraEnabled public List<SupportIssueOption> issueOptions;
    @AuraEnabled public List<PropertyOption> propertyOptions;      // projects, for "Select Property"
    @AuraEnabled public List<ProjectUnitGroup> projectUnitGroups;  // units per project
    @AuraEnabled public List<DlpLocationOption> dlpLocations;      // Location -> Master Category -> Sub Category
    @AuraEnabled public String emptyStateImageUrl;
}

public class SupportActionResponse {
    @AuraEnabled public Boolean success;
    @AuraEnabled public String title;
    @AuraEnabled public String message;
    @AuraEnabled public String serviceRequestId;
    // The new ticket's record id, so the page can upload its photos into the ticket's folder
    @AuraEnabled public String caseId;
}

// The customer's support page: their own cases, and the projects and units they have bought, for a new request.
// cacheable: the page wires this and calls refreshApex after a request is raised
@AuraEnabled(cacheable=true)
public static SupportPageData getSupportPageData() {
    try {
        SupportPageData data = new SupportPageData();
        data.description = 'Manage your support tickets with John Keells Properties by viewing or raising them '
            + 'below. Stay informed on your inquiries, access details of ongoing support issues, and respond '
            + 'promptly to updates. Our team is dedicated to providing you with effective support. For any '
            + 'questions or additional assistance, please don\u2019t hesitate to contact our support team.';

        Id accountId = getCurrentAccountId();
        data.serviceRequests = casesOf(accountId);
        Map<Id, PropertyOption> projectsById = new Map<Id, PropertyOption>();
        Map<Id, List<PropertyOption>> unitsByProject = new Map<Id, List<PropertyOption>>();
        Set<Id> seenUnits = new Set<Id>();
        for (Opportunity booking : bookingsOf(accountId)) {
            Id projectId = booking.Unit__r.Floor__r.Block__r.Project__c;
            String projectName = booking.Unit__r.Floor__r.Block__r.Project__r == null
                ? null : booking.Unit__r.Floor__r.Block__r.Project__r.Name;
            if (projectId == null) {
                projectId = booking.Project__c;
                projectName = booking.Project__r == null ? '' : booking.Project__r.Name;
            }
            if (projectId == null) {
                continue;
            }
            if (!projectsById.containsKey(projectId)) {
                projectsById.put(projectId, buildOption(projectName, projectId));
                unitsByProject.put(projectId, new List<PropertyOption>());
            }
            if (booking.Unit__c != null && !seenUnits.contains(booking.Unit__c)) {
                seenUnits.add(booking.Unit__c);
                unitsByProject.get(projectId).add(buildOption(booking.Unit__r.Unit_Name_Code__c, booking.Unit__c));
            }
        }
        data.propertyOptions = projectsById.values();
        data.projectUnitGroups = new List<ProjectUnitGroup>();
        for (Id projectId : projectsById.keySet()) {
            ProjectUnitGroup unitsOfProject = new ProjectUnitGroup();
            unitsOfProject.project = projectId;
            unitsOfProject.units = unitsByProject.get(projectId);
            data.projectUnitGroups.add(unitsOfProject);
        }
        // The filter offers the projects of the customer's units and of their own cases
        Map<String, PropertyOption> filters = new Map<String, PropertyOption>();
        for (PropertyOption project : projectsById.values()) {
            if (String.isNotBlank(project.label)) {
                filters.put(project.label, buildOption(project.label, project.label));
            }
        }
        for (SupportServiceRequest request : data.serviceRequests) {
            if (String.isNotBlank(request.projectName)) {
                filters.put(request.projectName, buildOption(request.projectName, request.projectName));
            }
        }
        data.projectFilters = new List<PropertyOption>{ buildOption('All Projects', '') };
        data.projectFilters.addAll(filters.values());

        // "Select an issue" is the Case Type picklist, less the types a customer does not raise themselves
        data.issueOptions = new List<SupportIssueOption>();
        for (Schema.PicklistEntry entry : Case.Type.getDescribe().getPicklistValues()) {
            if (entry.isActive() && isCustomerIssueType(entry.getValue())) {
                data.issueOptions.add(buildIssueOption(entry.getLabel(), entry.getValue(), DLP_ISSUE.equals(entry.getValue())));
            }
        }
        data.dlpLocations = buildDlpLocations();
        data.unitDlps = unitDlpsOf(accountId);
        data.dlpPeriods = new List<DlpPeriod>();
        for (DlpPeriod period : data.unitDlps) {
            if (period.running) {
                data.dlpPeriods.add(period);
            }
        }
        if (!data.dlpPeriods.isEmpty()) {
            data.dlpStartDate = data.dlpPeriods[0].startDate;
            data.dlpEndDate = data.dlpPeriods[0].endDate;
            data.dlpLabel = data.dlpPeriods[0].label;
        }
        data.emptyStateImageUrl = '/resource/SupportEmptyState';
        return data;
    } catch (Exception e) {
        throw buildAuraException('Unable to load support data: ' + e.getMessage());
    }
}

// A DLP runs once activated at handover and inside the unit's DLP dates (Case_DlpIssue.windowProblem, the rule the
// ticket itself is held to).
// Every unit the customer has bought, once, with its defects liability period: the dates while it runs, else
// "DLP not started" or "DLP is expired" (the mobile app's words). The Support page's unit filter lists these.
private static List<DlpPeriod> unitDlpsOf(Id accountId) {
    List<DlpPeriod> periods = new List<DlpPeriod>();
    Set<Id> listed = new Set<Id>();
    Date today = Date.today();
    Set<Id> unitIds = new Set<Id>();
    for (Opportunity booking : bookingsOf(accountId)) {
        unitIds.add(booking.Unit__c);
    }
    Map<Id, Unit__c> units = Case_DlpIssue.unitsWithLiveBooking(unitIds);
    for (Opportunity booking : bookingsOf(accountId)) {
        if (listed.contains(booking.Unit__c)) {
            continue;
        }
        // a cancelled booking is not the customer's unit any more (a Deed of Assignment cancels the seller's booking)
        if (booking.StageName == Case_DlpIssue.STAGE_CANCELLED) {
            continue;
        }
        Unit__c unit = units.get(booking.Unit__c);
        listed.add(booking.Unit__c);
        // the window of the customer's own booking: running once their handover is done and the dates are reached
        Boolean isRunning = Case_DlpIssue.windowProblem(unit, booking, today) == null;
        DlpPeriod period = new DlpPeriod();
        period.running = isRunning;
        period.opportunityId = booking.Id;
        period.unitName = booking.Unit__r == null ? '' : booking.Unit__r.Unit_Name_Code__c;
        period.projectName = booking.Unit__r != null && booking.Unit__r.Floor__r != null
            && booking.Unit__r.Floor__r.Block__r != null && booking.Unit__r.Floor__r.Block__r.Project__r != null
                ? booking.Unit__r.Floor__r.Block__r.Project__r.Name
                : (booking.Project__r == null ? '' : booking.Project__r.Name);
        period.startDate = unit == null ? '' : fmtDate(unit.DLP_Start_Date__c);
        period.endDate = unit == null ? '' : fmtDate(unit.DLP_End_Date__c);
        String unitPart = String.isBlank(period.unitName) ? '' : ' - ' + period.unitName;
        // expired only once the customer's own booking reached its DLP: a unit's old dates from another booking do not count
        Boolean reachedDlp = booking.StageName == Case_DlpIssue.STAGE_ACTIVE
            || booking.StageName == Case_DlpIssue.STAGE_IN_PROGRESS || booking.StageName == 'Closed Won';
        Boolean isOver = reachedDlp && unit != null && unit.DLP_End_Date__c != null && today > unit.DLP_End_Date__c;
        period.label = 'Defects Liability Period(DLP)' + unitPart + ': '
            + (isRunning ? period.startDate + '-' + period.endDate : (isOver ? 'DLP is expired' : 'DLP not started'));
        periods.add(period);
    }
    return periods;
}

// The account's bookings that carry a unit: what the customer has bought
// An issue type the customer may raise from the portal
private static Boolean isCustomerIssueType(String type) {
    return String.isNotBlank(type) && !TYPES_NOT_FOR_CUSTOMERS.contains(type.trim().toLowerCase());
}

/**
 * The customer's booking of the unit they entered: the unit's id (as the form sent it before), or its unit number as
 * typed - matched without regard to case or spaces among their own units in the chosen property. A number that is not
 * theirs is refused with the unit numbers they do have there.
 */
private static Opportunity bookingForTicket(Id accountId, String propertyId, String unitEntered) {
    String typed = unitEntered.trim();
    List<Opportunity> inProperty = new List<Opportunity>();
    for (Opportunity owned : bookingsOf(accountId)) {
        if (String.valueOf(owned.Unit__c) == typed) {
            return owned;
        }
        Id projectId = owned.Unit__r.Floor__r.Block__r.Project__c != null
            ? owned.Unit__r.Floor__r.Block__r.Project__c : owned.Project__c;
        if (String.valueOf(projectId) == propertyId) {
            inProperty.add(owned);
        }
    }
    String wanted = typed.deleteWhitespace().toUpperCase();
    List<String> theirs = new List<String>();
    String projectName = '';
    for (Opportunity owned : inProperty) {
        String code = owned.Unit__r.Unit_Name_Code__c == null ? '' : owned.Unit__r.Unit_Name_Code__c;
        if (code.deleteWhitespace().toUpperCase() == wanted) {
            return owned;
        }
        if (!theirs.contains(code)) {
            theirs.add(code);
        }
        projectName = owned.Unit__r.Floor__r.Block__r.Project__r.Name != null
            ? owned.Unit__r.Floor__r.Block__r.Project__r.Name : owned.Project__r.Name;
    }
    if (theirs.isEmpty()) {
        throw buildAuraException(CASE_UNIT_UNKNOWN);
    }
    throw buildAuraException(String.format(CASE_UNIT_NOT_IN_PROPERTY, new List<Object>{ typed, projectName, String.join(theirs, ', ') }));
}

private static List<Opportunity> bookingsOf(Id accountId) {
    if (accountId == null) {
        return new List<Opportunity>();
    }
    return [
        SELECT Id, StageName, Project__c, Project__r.Name, Unit__c, Unit__r.Unit_Name_Code__c,
            Unit__r.Floor__r.Block__r.Project__c, Unit__r.Floor__r.Block__r.Project__r.Name, CS_Member__c,
            DLP_Start_Date__c, DLP_End_Date__c
        FROM Opportunity
        WHERE AccountId = :accountId AND Unit__c != null
        WITH SYSTEM_MODE
        ORDER BY Unit__r.Unit_Name_Code__c
    ];
}

// Every case this customer has raised, newest first
private static List<SupportServiceRequest> casesOf(Id accountId) {
    List<SupportServiceRequest> requests = new List<SupportServiceRequest>();
    if (accountId == null) {
        return requests;
    }
    for (Case ticket : [
        SELECT Id, CaseNumber, Subject, Description, Type, Status, CreatedDate,
            Project__r.Name, Unit__r.Unit_Name_Code__c
        FROM Case
        WHERE AccountId = :accountId
        WITH SYSTEM_MODE
        ORDER BY CreatedDate DESC
    ]) {
        SupportServiceRequest request = new SupportServiceRequest();
        request.id = ticket.Id;
        request.serviceRequestId = ticket.CaseNumber;
        request.subject = ticket.Subject;
        request.description = ticket.Description;
        request.projectName = ticket.Project__r == null ? '' : ticket.Project__r.Name;
        request.propertyName = request.projectName;
        request.unitName = ticket.Unit__r == null ? '' : ticket.Unit__r.Unit_Name_Code__c;
        request.type = ticket.Type;
        request.status = ticket.Status;
        request.createdDate = ticket.CreatedDate.format('dd/MM/yyyy');
        request.isDlp = Case_DlpIssue.isDLP(ticket);
        request.canResolve = Case_DlpIssue.canCustomerResolve(ticket);
        requests.add(request);
    }
    return requests;
}


// "Raise a Service Request": a Case on the customer's own unit, owned by the CS Member of that booking.
@AuraEnabled
public static SupportActionResponse createServiceRequest(
    String issueType,
    String propertyName,
    String unitNumber,
    String subject,
    String description,
    String dlpLocation,
    String dlpMasterCategory,
    String dlpSubCategory,
    String contactPreference
) {
    String type = issueType == null ? '' : issueType.trim();
    // "Others" on the form: optional, the ticket's subject when given
    String heading = subject == null ? '' : subject.trim();
    String detail = description == null ? '' : description.trim();
    if (String.isBlank(type) || String.isBlank(propertyName) || String.isBlank(unitNumber) || String.isBlank(detail)) {
        throw buildAuraException(CASE_FIELDS_REQUIRED);
    }
    if (!isCustomerIssueType(type)) {
        throw buildAuraException(CASE_TYPE_NOT_OFFERED);
    }
    if (heading.length() > 255) {
        throw buildAuraException(CASE_SUBJECT_TOO_LONG);
    }
    if (DLP_ISSUE.equals(type)
            && (String.isBlank(dlpLocation) || String.isBlank(dlpMasterCategory) || String.isBlank(dlpSubCategory))) {
        throw buildAuraException(CASE_DLP_REQUIRED);
    }
    Id accountId = getCurrentAccountId();
    if (accountId == null) {
        throw buildAuraException(CASE_NOT_A_CUSTOMER);
    }
    // The unit must be one this customer has bought; its booking gives the opportunity and the CS Member
    Opportunity booking = bookingForTicket(accountId, propertyName, unitNumber);
    // A defect can only be reported while the unit's defects liability period is running - activated at handover
    // and inside its DLP dates (BRD QC 13, QC 14.7). The trigger holds every ticket to the same rule.
    if (DLP_ISSUE.equals(type)) {
        Unit__c unit = Case_DlpIssue.unitsWithLiveBooking(new Set<Id>{ booking.Unit__c }).get(booking.Unit__c);
        String closed = Case_DlpIssue.windowProblem(unit, Case_DlpIssue.liveBooking(unit), Date.today());
        if (closed != null) {
            throw buildAuraException(closed);
        }
    }
    Id projectId = booking.Unit__r.Floor__r.Block__r.Project__c != null
        ? booking.Unit__r.Floor__r.Block__r.Project__c : booking.Project__c;
    Case ticket = new Case(
        AccountId = accountId,
        ContactId = currentContactId(),
        Opportunity__c = booking.Id,
        Project__c = projectId,
        Unit__c = booking.Unit__c,
        Type = type,
        Subject = String.isNotBlank(heading) ? heading : type + ' - ' + booking.Unit__r.Unit_Name_Code__c,
        Description = detail,
        Origin = CASE_ORIGIN,
        Status = CASE_STATUS
    );
    if (DLP_ISSUE.equals(type)) {
        ticket.Location__c = dlpLocation;
        ticket.Master_Category__c = dlpMasterCategory;
        ticket.Sub_category__c = dlpSubCategory;
        if (String.isNotBlank(contactPreference)) {
            ticket.DLP_Contact_Preference__c = contactPreference;
        }
    }
    if (booking.CS_Member__c != null) {
        ticket.OwnerId = booking.CS_Member__c;
    }
    try {
        insert as system ticket;
    } catch (DmlException e) {
        System.debug(LoggingLevel.ERROR, 'Customer Portal service request not saved: ' + e.getMessage());
        // A rule of the ticket (a closed DLP window, for one) is the customer's answer; anything else is ours
        if (e.getDmlType(0) == StatusCode.FIELD_CUSTOM_VALIDATION_EXCEPTION) {
            throw buildAuraException(e.getDmlMessage(0));
        }
        throw buildAuraException(CASE_NOT_SAVED);
    }
    SupportActionResponse response = new SupportActionResponse();
    response.success = true;
    response.title = 'Your service request has been raised!';
    response.message = 'We have received your service request and it is now being reviewed by our team. '
        + 'You will receive a response shortly. Thank you for contacting John Keells Properties. '
        + 'For any questions or assistance, please don\u2019t hesitate to contact our support team.';
    response.serviceRequestId = [SELECT CaseNumber FROM Case WHERE Id = :ticket.Id WITH SYSTEM_MODE].CaseNumber;
    response.caseId = ticket.Id;
    return response;
}

// BRD QC 18.1, path A: the customer confirms the fix on their own DLP ticket and it closes as "Issue Closed"
@AuraEnabled
public static SupportActionResponse resolveServiceRequest(String caseId) {
    Id ticketId;
    try {
        ticketId = Id.valueOf(caseId);
    } catch (Exception notAnId) {
        throw buildAuraException('That ticket could not be found.');
    }
    String problem = Case_DlpIssue.resolveByCustomer(ticketId, UserInfo.getUserId());
    if (problem != null) {
        throw buildAuraException(problem);
    }
    SupportActionResponse response = new SupportActionResponse();
    response.success = true;
    response.title = 'Thank you for confirming';
    response.message = 'Your ticket is now closed. If the problem comes back, raise a new ticket while your Defects '
        + 'Liability Period is running.';
    response.serviceRequestId = [SELECT CaseNumber FROM Case WHERE Id = :ticketId WITH SYSTEM_MODE].CaseNumber;
    response.caseId = ticketId;
    return response;
}

// ---- Photos of a DLP defect (BRD QC 14.1), into the ticket's "Defect Photos" folder in SharePoint ----
@TestVisible private static final String DLP_PHOTO_FOLDER = 'Defect Photos';
@TestVisible private static final Set<String> DLP_PHOTO_TYPES = new Set<String>{ 'jpg', 'jpeg', 'png' };

// The ticket's photo folder once SharePoint has made it (a few seconds after the ticket), or null while it has not
@AuraEnabled
public static String ticketPhotoFolder(String caseId) {
    Document__c folder = photoFolderOf(caseId);
    return folder == null ? null : folder.Id;
}

// Starts the upload of one photo and returns SharePoint's upload address for its pieces
@AuraEnabled
public static String startTicketPhotoUpload(String caseId, String fileName) {
    String extension = fileName == null || !fileName.contains('.') ? '' : fileName.substringAfterLast('.').toLowerCase();
    if (!DLP_PHOTO_TYPES.contains(extension)) {
        throw buildAuraException(fileName + ' is not a photo. Choose a JPG or PNG image.');
    }
    Document__c folder = photoFolderOf(caseId);
    if (folder == null) {
        throw buildAuraException('Your ticket\'s photo folder is not ready yet. Please try again in a moment.');
    }
    try {
        return SharePointDocumentManagerController.startUploadSession(folder.Document_Id__c, fileName);
    } catch (Exception e) {
        System.debug(LoggingLevel.ERROR, 'DLP photo upload not started: ' + e.getMessage());
        throw buildAuraException('The photo could not be uploaded. Please try again.');
    }
}

@AuraEnabled
public static SharePointDocumentManagerController.ChunkResult uploadTicketPhotoChunk(String caseId, String uploadUrl,
        String base64Chunk, Long startByte, Long endByte, Long totalSize) {
    if (photoFolderOf(caseId) == null) {
        throw buildAuraException('That ticket could not be found.');
    }
    try {
        return SharePointDocumentManagerController.uploadBytes(uploadUrl, EncodingUtil.base64Decode(base64Chunk),
            startByte, endByte, totalSize);
    } catch (Exception e) {
        System.debug(LoggingLevel.ERROR, 'DLP photo piece not uploaded: ' + e.getMessage());
        throw buildAuraException('The photo could not be uploaded. Please try again.');
    }
}

@AuraEnabled
public static String finishTicketPhotoUpload(String caseId, String itemId, String fileName) {
    Document__c folder = photoFolderOf(caseId);
    if (folder == null) {
        throw buildAuraException('That ticket could not be found.');
    }
    try {
        return SharePointDocumentManagerController.saveSubDocument(folder.Id, itemId, fileName).storedName;
    } catch (Exception e) {
        System.debug(LoggingLevel.ERROR, 'DLP photo not saved: ' + e.getMessage());
        throw buildAuraException('The photo could not be saved. Please try again.');
    }
}

// The "Defect Photos" folder of one of this customer's own open DLP tickets, ready in SharePoint; null otherwise
private static Document__c photoFolderOf(String caseId) {
    Id accountId = getCurrentAccountId();
    Id ticketId;
    try {
        ticketId = Id.valueOf(caseId);
    } catch (Exception notAnId) {
        return null;
    }
    if (accountId == null) {
        return null;
    }
    List<Case> tickets = [
        SELECT Id, Type, Status FROM Case WHERE Id = :ticketId AND AccountId = :accountId WITH SYSTEM_MODE LIMIT 1
    ];
    if (tickets.isEmpty() || !Case_DlpIssue.isDLP(tickets[0]) || tickets[0].Status == Case_DlpIssue.STATUS_CLOSED) {
        return null;
    }
    List<Document__c> folders = [
        SELECT Id, Document_Id__c FROM Document__c
        WHERE Case__c = :ticketId AND Name = :DLP_PHOTO_FOLDER AND Document_Id__c != null WITH SYSTEM_MODE LIMIT 1
    ];
    return folders.isEmpty() ? null : folders[0];
}

private static Id currentContactId() {
    for (User me : [SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1]) {
        return me.ContactId;
    }
    return null;
}

private static SupportIssueOption buildIssueOption(String label, String value, Boolean requiresDetails) {
    SupportIssueOption opt = new SupportIssueOption();
    opt.label = label;
    opt.value = value;
    opt.requiresDetails = requiresDetails;
    return opt;
}

private static ProjectUnitGroup buildProjectUnitGroup(String project, List<String> unitNumbers) {
    ProjectUnitGroup g = new ProjectUnitGroup();
    g.project = project;
    g.units = new List<PropertyOption>();
    for (String u : unitNumbers) {
        g.units.add(buildOption(u, u));
    }
    return g;
}

// Location -> Master Category -> Sub Category exactly as the Customer App offers them (API_PicklistValues: the Case
// field dependency and the Case Sub Category Option mapping), so every value saves on the restricted picklists
private static List<DlpLocationOption> buildDlpLocations() {
    List<DlpLocationOption> locations = new List<DlpLocationOption>();
    for (API_PicklistValues.LocationOptionWrapper source : API_PicklistValues.caseLocationOptions()) {
        DlpLocationOption loc = new DlpLocationOption();
        loc.label = source.label;
        loc.value = source.value;
        loc.masterCategories = new List<DlpMasterCategoryOption>();
        for (API_PicklistValues.MasterCategoryOptionWrapper sourceMaster : source.masterCategories) {
            DlpMasterCategoryOption master = new DlpMasterCategoryOption();
            master.label = sourceMaster.label;
            master.value = sourceMaster.value;
            master.subCategories = new List<DlpSubCategoryOption>();
            for (API_PicklistValues.SubCategoryOptionWrapper sourceSub : sourceMaster.subCategories) {
                DlpSubCategoryOption sub = new DlpSubCategoryOption();
                sub.label = sourceSub.label;
                sub.value = sourceSub.value;
                master.subCategories.add(sub);
            }
            loc.masterCategories.add(master);
        }
        locations.add(loc);
    }
    return locations;
}

     public class EventWrapper {
        @AuraEnabled public String id;
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public String eventDate;
        @AuraEnabled public String startTime;
        @AuraEnabled public String endTime;
        @AuraEnabled public String location;
        @AuraEnabled public Boolean isRegistered;
    }

    public class EventRegistrationResponse {
        @AuraEnabled public Boolean success;
        @AuraEnabled public Boolean isRegistered;
        @AuraEnabled public String title;
        @AuraEnabled public String message;
        @AuraEnabled public String eventId;
    }

    // The events, from the Event records; the ones already over are left out. An event the customer's account has an
    // Event Registration for comes back as registered.
    // cacheable: the page wires this and calls refreshApex after a registration (the cache is per user)
    @AuraEnabled(cacheable=true)
    public static List<EventWrapper> getEvents() {
        try {
            Id accountId = getCurrentAccountId();
            Set<Id> registered = new Set<Id>();
            if (accountId != null) {
                for (Event_Registration__c booking : [
                    SELECT Event__c FROM Event_Registration__c WHERE Account__c = :accountId WITH SYSTEM_MODE
                ]) {
                    registered.add(booking.Event__c);
                }
            }
            // Coming up first (soonest first), then the ones already over (most recent first)
            List<EventWrapper> upcoming = new List<EventWrapper>();
            List<EventWrapper> past = new List<EventWrapper>();
            Datetime now = System.now();
            for (Event__c record : [
                SELECT Id, Name, Description__c, Start_Date_Time__c, End_Date_Time__c,
                    Venue__Street__s, Venue__City__s, Venue__StateCode__s, Venue__PostalCode__s, Venue__CountryCode__s
                FROM Event__c
                WITH SYSTEM_MODE
                ORDER BY Start_Date_Time__c
            ]) {
                EventWrapper item = new EventWrapper();
                item.id = record.Id;
                item.title = record.Name;
                item.description = record.Description__c;
                // One day shows one date; an event that runs over several days shows both
                Datetime startsAt = record.Start_Date_Time__c;
                Datetime endsAt = record.End_Date_Time__c;
                if (startsAt == null) {
                    item.eventDate = '';
                } else if (endsAt != null && endsAt.date() != startsAt.date()) {
                    item.eventDate = startsAt.format('MMM dd') + ' - ' + endsAt.format('MMM dd, yyyy');
                } else {
                    item.eventDate = startsAt.format('MMM dd, yyyy');
                }
                item.startTime = record.Start_Date_Time__c == null ? '' : record.Start_Date_Time__c.format('h:mm a');
                item.endTime = record.End_Date_Time__c == null ? '' : record.End_Date_Time__c.format('h:mm a');
                item.location = joinNonBlank(new List<String>{
                    record.Venue__Street__s, record.Venue__City__s, record.Venue__StateCode__s,
                    record.Venue__PostalCode__s, record.Venue__CountryCode__s
                });
                item.isRegistered = registered.contains(record.Id);
                Datetime ends = record.End_Date_Time__c == null ? record.Start_Date_Time__c : record.End_Date_Time__c;
                if (ends == null || ends >= now) {
                    upcoming.add(item);
                } else {
                    past.add(item);
                }
            }
            // the ones already over come after, most recent first (Apex cannot insert at 0 in an empty list)
            for (Integer i = past.size() - 1; i >= 0; i--) {
                upcoming.add(past[i]);
            }
            return upcoming;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Customer Portal events: ' + e.getTypeName() + ' at line '
                + e.getLineNumber() + ': ' + e.getMessage());
            throw buildAuraException('Unable to load events: ' + e.getMessage());
        }
    }

    // "Register Now": an Event Registration for the customer's account, once per event
    @AuraEnabled
    public static EventRegistrationResponse registerForEvent(String eventId, String eventTitle, String eventDate,
            String startTime, String endTime, String eventLocation) {
        if (String.isBlank(eventId)) {
            throw buildAuraException('Event id and title are required.');
        }
        try {
            Id accountId = getCurrentAccountId();
            if (accountId == null) {
                throw buildAuraException('Only customers can register for an event.');
            }
            Id recordId = Id.valueOf(eventId);
            List<Event__c> events = [SELECT Id, Name FROM Event__c WHERE Id = :recordId WITH SYSTEM_MODE LIMIT 1];
            if (events.isEmpty()) {
                throw buildAuraException('This event is no longer available.');
            }
            EventRegistrationResponse response = new EventRegistrationResponse();
            response.eventId = eventId;
            response.isRegistered = true;
            response.success = true;
            response.title = 'Registration Successful';
            Integer already = [
                SELECT COUNT() FROM Event_Registration__c
                WHERE Account__c = :accountId AND Event__c = :recordId WITH SYSTEM_MODE
            ];
            if (already > 0) {
                response.message = 'You are already registered for this event.';
                return response;
            }
            insert as system new Event_Registration__c(Account__c = accountId, Event__c = recordId);
            response.message = 'You have been registered for this event.';
            return response;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw buildAuraException('Unable to register for the event: ' + e.getMessage());
        }
    }

    public class FAQItem {
        @AuraEnabled public String id;
        @AuraEnabled public String question;
        @AuraEnabled public String answer;
        @AuraEnabled public Integer displayOrder;
    }

    public class FAQCategory {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public List<FAQItem> faqs;
    }

    public class FAQPageData {
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public List<FAQCategory> categories;
    }

    @AuraEnabled(cacheable=true)
    public static FAQPageData getFAQs() {
        try {
            FAQPageData data = new FAQPageData();

            data.title = 'FAQ\u2019s';
            data.description = 'Explore answers to common questions about John Keells Properties below. '
                + 'Find information on bookings, payments, property features, and more. Our FAQ section '
                + 'aims to provide clarity and assistance. For any questions not covered here, please '
                + 'contact our support team. We\u2019re here to help!';

            data.categories = buildFaqCategories();

            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load FAQs: ' + e.getMessage());
        }
    }

    // The FAQ records, grouped under one tab per Type, in the order the Type picklist defines
    private static List<FAQCategory> buildFaqCategories() {
        Map<String, FAQCategory> byType = new Map<String, FAQCategory>();
        List<FAQCategory> categories = new List<FAQCategory>();
        // the picklist order decides the tab order, so a new Type appears without a code change
        for (Schema.PicklistEntry entry : FAQ__c.Type__c.getDescribe().getPicklistValues()) {
            if (!entry.isActive()) {
                continue;
            }
            FAQCategory category = new FAQCategory();
            category.key = entry.getValue().toLowerCase().replaceAll('[^a-z0-9]+', '-');
            category.label = entry.getLabel();
            category.faqs = new List<FAQItem>();
            byType.put(entry.getValue(), category);
            categories.add(category);
        }
        Integer order = 0;
        for (FAQ__c faq : [
            SELECT Id, Type__c, Question__c, Answer__c
            FROM FAQ__c
            WHERE Type__c != null
            WITH SYSTEM_MODE
            ORDER BY Type__c, Name
        ]) {
            if (String.isBlank(faq.Question__c)) {
                continue;   // a long text field cannot be filtered in SOQL
            }
            FAQCategory category = byType.get(faq.Type__c);
            if (category == null) {
                // a Type that is no longer in the picklist still gets its own tab
                category = new FAQCategory();
                category.key = faq.Type__c.toLowerCase().replaceAll('[^a-z0-9]+', '-');
                category.label = faq.Type__c;
                category.faqs = new List<FAQItem>();
                byType.put(faq.Type__c, category);
                categories.add(category);
            }
            FAQItem item = new FAQItem();
            item.id = faq.Id;
            item.question = faq.Question__c;
            item.answer = faq.Answer__c;
            item.displayOrder = ++order;
            category.faqs.add(item);
        }
        // tabs with no questions are not shown
        List<FAQCategory> withQuestions = new List<FAQCategory>();
        for (FAQCategory category : categories) {
            if (!category.faqs.isEmpty()) {
                withQuestions.add(category);
            }
        }
        return withQuestions;
    }


    public class DocImage {
        @AuraEnabled public String url;
        @AuraEnabled public Integer displayOrder;
    }

    public class DocumentWrapper {
        @AuraEnabled public String id;
        // The file's name without its extension, as the row shows it
        @AuraEnabled public String name;
        @AuraEnabled public String fileName;
        // "pdf", "png" ... - what the viewer needs to know before it has the file's address
        @AuraEnabled public String fileType;
        // Not filled in: SharePoint's addresses are short-lived, so the page asks getMyDocumentLink on a click
        @AuraEnabled public String documentUrl;
    }

    public class DocumentCategory {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public List<DocumentWrapper> documents;
    }

    public class DocumentProject {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String address;
        @AuraEnabled public List<DocImage> images;
        @AuraEnabled public List<DocumentCategory> documentCategories;
    }

    public class MyDocumentsPageData {
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public List<DocumentProject> projects;
    }

    @AuraEnabled(cacheable=true)
    public static MyDocumentsPageData getMyDocumentsPageData() {
        try {
            MyDocumentsPageData data = new MyDocumentsPageData();

            data.title = 'My Documents';
            data.description = 'Manage your documents with John Keells Properties by viewing, downloading, '
                + 'and organizing them in one place. Access important files, agreements, reports, and '
                + 'supporting documents whenever needed. Stay up to date with your records and ensure all '
                + 'required documentation is readily available. For any questions or assistance regarding '
                + 'your documents, please contact our support team.';

            data.projects = buildDocumentProjects();

            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load documents: ' + e.getMessage());
        }
    }

    /**
     * One card per unit the customer has bought, with the documents kept on their bookings of it, as the mobile app
     * lists them (API_DocumentDetails): a tab per document folder (My Documents, Property Documents, Home Loan ...)
     * holding its files. A folder with no files yet still gets its tab. No file address is worked out here: SharePoint's
     * addresses are short-lived, so the page asks getMyDocumentLink for one when a file is opened.
     */
    private static List<DocumentProject> buildDocumentProjects() {
        List<DocumentProject> cards = new List<DocumentProject>();
        Id accountId = getCurrentAccountId();
        if (accountId == null) {
            return cards;
        }

        // The customer's units in the order they were bought, and every booking of each
        List<Id> unitOrder = new List<Id>();
        Map<Id, Opportunity> firstBookingOf = new Map<Id, Opportunity>();
        Map<Id, Id> unitOfBooking = new Map<Id, Id>();
        Set<Id> projectIds = new Set<Id>();
        for (Opportunity booking : [
            SELECT Id, Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Floor__r.Block__r.Project__c
            FROM Opportunity
            WHERE AccountId = :accountId AND Unit__c != null
            WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC
            LIMIT 200
        ]) {
            unitOfBooking.put(booking.Id, booking.Unit__c);
            if (!firstBookingOf.containsKey(booking.Unit__c)) {
                firstBookingOf.put(booking.Unit__c, booking);
                unitOrder.add(booking.Unit__c);
                Id projectId = projectIdOf(booking.Unit__r);
                if (projectId != null) {
                    projectIds.add(projectId);
                }
            }
        }
        if (unitOrder.isEmpty()) {
            return cards;
        }

        Map<Id, Project__c> projects = new Map<Id, Project__c>([
            SELECT Id, Name, Project_Type__c, Project_Location__c, Project_Location__Street__s,
                   Project_Location__City__s, Project_Location__StateCode__s, Project_Location__PostalCode__s,
                   Project_Location__CountryCode__s
            FROM Project__c
            WHERE Id IN :projectIds
            WITH SYSTEM_MODE
        ]);
        Map<Id, List<String>> photosByProject = projectPhotos(projects.values());
        Map<Id, List<DocumentCategory>> categoriesByUnit = documentCategoriesOf(unitOfBooking, accountId);

        for (Id unitId : unitOrder) {
            Opportunity booking = firstBookingOf.get(unitId);
            Project__c project = projects.get(projectIdOf(booking.Unit__r));
            DocumentProject card = new DocumentProject();
            card.id = String.valueOf(unitId);
            card.name = project == null ? '' : project.Name;
            // The unit first, so two units in one project are told apart, then the project's address
            card.address = joinNonBlank(new List<String>{
                booking.Unit__r.Unit_Name_Code__c,
                project == null ? null : joinNonBlank(new List<String>{
                    withoutTrailingComma(project.Project_Location__Street__s),
                    withoutTrailingComma(project.Project_Location__City__s),
                    withoutTrailingComma(project.Project_Location__StateCode__s),
                    withoutTrailingComma(project.Project_Location__PostalCode__s),
                    withoutTrailingComma(project.Project_Location__CountryCode__s)
                })
            });
            card.images = new List<DocImage>();
            List<String> photos = project == null ? null : photosByProject.get(project.Id);
            for (String url : photos == null ? new List<String>() : photos) {
                DocImage image = new DocImage();
                image.url = url;
                image.displayOrder = card.images.size() + 1;
                card.images.add(image);
            }
            List<DocumentCategory> categories = categoriesByUnit.get(unitId);
            card.documentCategories = categories == null ? new List<DocumentCategory>() : categories;
            cards.add(card);
        }
        return cards;
    }

    // The folders the Figma shows first, in its order; any other folder follows in name order
    private static final List<String> FIRST_DOCUMENT_FOLDERS = new List<String>{ 'my documents', 'property documents' };

    /**
     * The document folders (Document__c) on the given bookings and their files, one tab per folder name per unit. The
     * folders kept once on the customer themselves (My Documents) are shown with every unit of theirs.
     */
    private static Map<Id, List<DocumentCategory>> documentCategoriesOf(Map<Id, Id> unitOfBooking, Id accountId) {
        Map<Id, List<DocumentCategory>> result = new Map<Id, List<DocumentCategory>>();
        List<Document__c> folders = new List<Document__c>();
        for (Document__c folder : DocumentCreationHandler.accountLevelDocuments(new Set<Id>{ accountId })) {
            if (String.isNotBlank(folder.Name)) {
                folders.add(folder);
            }
        }
        folders.addAll([
            SELECT Id, Name, Opportunity__c
            FROM Document__c
            WHERE Opportunity__c IN :unitOfBooking.keySet() AND Name != null
            WITH SYSTEM_MODE
            ORDER BY Name ASC, Id ASC
        ]);
        Set<Id> everyUnit = new Set<Id>(unitOfBooking.values());
        if (folders.isEmpty()) {
            return result;
        }
        Map<Id, List<Sub_Document__c>> filesByFolder = new Map<Id, List<Sub_Document__c>>();
        for (Sub_Document__c file : [
            SELECT Id, Name, Document__c
            FROM Sub_Document__c
            WHERE Document__c IN :new Map<Id, Document__c>(folders).keySet()
            WITH SYSTEM_MODE
            ORDER BY Name ASC, Id ASC
        ]) {
            if (!filesByFolder.containsKey(file.Document__c)) {
                filesByFolder.put(file.Document__c, new List<Sub_Document__c>());
            }
            filesByFolder.get(file.Document__c).add(file);
        }

        // Per unit: the tabs by folder name (two bookings of one unit share a tab), in the order first met
        Map<Id, Map<String, DocumentCategory>> byNameOfUnit = new Map<Id, Map<String, DocumentCategory>>();
        Map<Id, List<String>> namesOfUnit = new Map<Id, List<String>>();
        for (Document__c folder : folders) {
            Set<Id> unitsOfFolder = folder.Opportunity__c == null
                ? everyUnit : new Set<Id>{ unitOfBooking.get(folder.Opportunity__c) };
            for (Id unitId : unitsOfFolder) {
                if (!byNameOfUnit.containsKey(unitId)) {
                    byNameOfUnit.put(unitId, new Map<String, DocumentCategory>());
                    namesOfUnit.put(unitId, new List<String>());
                }
                String label = folder.Name.trim();
                String name = label.toLowerCase();
                DocumentCategory category = byNameOfUnit.get(unitId).get(name);
                if (category == null) {
                    category = new DocumentCategory();
                    category.label = label;
                    category.documents = new List<DocumentWrapper>();
                    byNameOfUnit.get(unitId).put(name, category);
                    namesOfUnit.get(unitId).add(name);
                }
                List<Sub_Document__c> files = filesByFolder.get(folder.Id);
                for (Sub_Document__c file : files == null ? new List<Sub_Document__c>() : files) {
                    DocumentWrapper doc = new DocumentWrapper();
                    doc.id = file.Id;
                    doc.fileName = file.Name;
                    doc.name = withoutExtension(file.Name);
                    doc.fileType = fileExtension(file.Name);
                    category.documents.add(doc);
                }
            }
        }

        for (Id unitId : namesOfUnit.keySet()) {
            List<String> ordered = new List<String>();
            for (String preferred : FIRST_DOCUMENT_FOLDERS) {
                if (byNameOfUnit.get(unitId).containsKey(preferred)) {
                    ordered.add(preferred);
                }
            }
            for (String name : namesOfUnit.get(unitId)) {
                if (!ordered.contains(name)) {
                    ordered.add(name);
                }
            }
            List<DocumentCategory> tabs = new List<DocumentCategory>();
            Set<String> usedKeys = new Set<String>();
            for (String name : ordered) {
                DocumentCategory category = byNameOfUnit.get(unitId).get(name);
                category.key = uniqueKey(categoryKey(category.label), usedKeys);
                tabs.add(category);
            }
            result.put(unitId, tabs);
        }
        return result;
    }

    // "My Documents" -> "myDocuments" (the page opens on that tab first)
    private static String categoryKey(String label) {
        String key = '';
        for (String word : label.toLowerCase().split('[^a-z0-9]+')) {
            if (String.isNotBlank(word)) {
                key += key == '' ? word : word.capitalize();
            }
        }
        return key == '' ? 'documents' : key;
    }

    // The page keys its tabs by this, so two never share one
    private static String uniqueKey(String key, Set<String> used) {
        String candidate = key;
        Integer n = 2;
        while (used.contains(candidate)) {
            candidate = key + n++;
        }
        used.add(candidate);
        return candidate;
    }

    // "Sale Deed.pdf" -> "Sale Deed"
    private static String withoutExtension(String fileName) {
        if (String.isBlank(fileName)) {
            return '';
        }
        String name = fileName.trim();
        Integer dot = name.lastIndexOf('.');
        return dot <= 0 ? name : name.substring(0, dot);
    }

    private static final String DOCUMENT_NOT_YOURS = 'This document is not available on your account.';
    private static final String DOCUMENT_UNREACHABLE = 'This document cannot be opened right now. Please try again in a moment.';

    /**
     * The address one of the customer's documents opens at, asked for on the click because SharePoint's addresses
     * last minutes to an hour. A download, or a picture to show, gets the file itself; any other preview gets
     * SharePoint's own viewer page, which shows a PDF or an Office file instead of downloading it. Only a file kept on
     * one of the signed-in customer's own bookings is answered.
     *
     * @param purpose 'download' or 'preview'
     */
    @AuraEnabled
    public static String getMyDocumentLink(String documentId, String purpose) {
        Id accountId = getCurrentAccountId();
        Id fileId;
        try {
            fileId = String.isBlank(documentId) ? null : Id.valueOf(documentId.trim());
        } catch (Exception notAnId) {
            fileId = null;
        }
        if (accountId == null || fileId == null || fileId.getSObjectType() != Sub_Document__c.SObjectType) {
            throw buildAuraException(DOCUMENT_NOT_YOURS);
        }
        List<Sub_Document__c> files = [
            SELECT Id, Name, Item_Id__c, Document__r.Opportunity__c, Document__r.Opportunity__r.AccountId, Document__r.Account__c
            FROM Sub_Document__c
            WHERE Id = :fileId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        // A file in one of the customer's bookings, or in a folder kept on the customer themselves (My Documents)
        Document__c folder = files.isEmpty() ? null : files[0].Document__r;
        Boolean theirs = folder != null && (folder.Opportunity__c != null
            ? folder.Opportunity__r.AccountId == accountId
            : folder.Account__c == accountId);
        if (!theirs) {
            throw buildAuraException(DOCUMENT_NOT_YOURS);
        }
        Sub_Document__c file = files[0];
        Boolean wantsTheFile = purpose == 'download' || CONSTRUCTION_IMAGE_TYPES.contains(fileExtension(file.Name));
        String url = wantsTheFile ? SharePointLinks.urlFor(file) : SharePointLinks.viewUrlFor(file);
        if (String.isBlank(url)) {
            throw buildAuraException(DOCUMENT_UNREACHABLE);
        }
        return url;
    }

    public class SimplePageData {
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        // Rich text (HTML) kept on the Portal Info record of Type "Customer", as the partner portal does with its own
        @AuraEnabled public String body;
    }

    // Portal_Info__c.Type__c of the customer portal's record (one record per Type, see PortalInfoTrigger)
    private static final String CUSTOMER_INFO = 'Customer';

    // The About Us and Terms & Conditions text of the customer portal; blank until the record is filled in
    private static Portal_Info__c customerInfo() {
        for (Portal_Info__c record : [
            SELECT About_Us__c, Terms_Condition__c
            FROM Portal_Info__c
            WHERE Type__c = :CUSTOMER_INFO
            WITH SYSTEM_MODE
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ]) {
            return record;
        }
        return new Portal_Info__c();
    }

    @AuraEnabled(cacheable=true)
    public static SimplePageData getAboutUsData() {
        try {
            SimplePageData data = new SimplePageData();
            data.title = 'About Us';
            data.description = 'Update your personal information, manage preferences on your John Keells '
                + 'Properties profile dashboard.';
            data.body = customerInfo().About_Us__c;
            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load About Us content: ' + e.getMessage());
        }
    }

    @AuraEnabled(cacheable=true)
    public static SimplePageData getTermsConditionsData() {
        try {
            SimplePageData data = new SimplePageData();
            data.title = 'Terms & Conditions';
            data.description = 'Explore the terms and conditions of John Keells Properties. for comprehensive '
                + 'guidelines and policies. Understand your rights and responsibilities, and stay informed '
                + 'about our procedures and regulations. Our terms and conditions aim to provide clarity and '
                + 'ensure a smooth experience. For more details or specific inquiries, please feel free to '
                + 'reach out to our team.';
            data.body = customerInfo().Terms_Condition__c;
            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load Terms & Conditions content: ' + e.getMessage());
        }
    }

     public class DashHeroSlide {
        @AuraEnabled public String id;
        @AuraEnabled public String title;
        @AuraEnabled public String subtitle;
        @AuraEnabled public String imageUrl;
        @AuraEnabled public Integer displayOrder;
    }
 
    public class DashQuickLink {
        @AuraEnabled public String label;
        @AuraEnabled public String page;    
        @AuraEnabled public String iconKey;   
    }
 
    public class DashSupportData {
        @AuraEnabled public Integer pendingCount;
        @AuraEnabled public String status;
        @AuraEnabled public Integer progress; 
        // One entry per unit the customer has bought, as on the Handover card; the card shows one at a time and its
        // arrow moves to the next
        @AuraEnabled public List<DashSupportUnit> units;
    }

    public class DashSupportUnit {
        @AuraEnabled public String unitId;
        @AuraEnabled public String projectName;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public Integer pendingCount;
        @AuraEnabled public Integer progress;
    }
 
    public class DashHandoverSummary {
        @AuraEnabled public Integer percentage;
        @AuraEnabled public String status;
        // One entry per unit the customer has bought; the card shows one at a time and its arrow moves to the next
        @AuraEnabled public List<DashHandoverUnit> units;
    }

    public class DashHandoverUnit {
        @AuraEnabled public String unitId;
        @AuraEnabled public String projectName;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public Integer percentage;
        @AuraEnabled public String status;
    }
 
    public class DashboardData {
        @AuraEnabled public String customerName;
        @AuraEnabled public String customerId;
        @AuraEnabled public String dashboardDate;
        @AuraEnabled public List<DashHeroSlide> heroSlides;
        @AuraEnabled public List<DashQuickLink> quickLinks;
        @AuraEnabled public DashSupportData supportData;
        @AuraEnabled public DashHandoverSummary handoverData;
    }
 
     public class HandoverChecklistItem {
        @AuraEnabled public String id;
        @AuraEnabled public Integer srNo;
        @AuraEnabled public String activity;
        @AuraEnabled public String description;
        @AuraEnabled public String status;   // 'Completed' | 'Pending'
        @AuraEnabled public String remarks;
    }

    public class HandoverChecklistCard {
        @AuraEnabled public String id;
        @AuraEnabled public String title;          // 'Type A'
        @AuraEnabled public String description;    // 'No action items required'
        @AuraEnabled public Integer actionItemCount;
        @AuraEnabled public String status;         // 'Completed' | 'In Progress'
        @AuraEnabled public String statusClass;    // 'completed' | 'inprogress'
        @AuraEnabled public String imageUrl;       // reserved for a real illustration later
        @AuraEnabled public Integer displayOrder;
        @AuraEnabled public List<HandoverChecklistItem> checklistItems;
    }

    public class HandoverProperty {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String projectName;
        @AuraEnabled public String imageUrl;
        @AuraEnabled public String unitTypes;      // e.g. '2 | 3 | 4 RESIDENCES'
    }

    public class HandoverPageData {
        @AuraEnabled public String title;
        @AuraEnabled public List<HandoverProperty> properties;
        @AuraEnabled public HandoverProperty selectedProperty;
        @AuraEnabled public List<HandoverChecklistCard> checklistCards;
    }
 
    @AuraEnabled(cacheable=true)
    public static DashboardData getDashboardData() {
        try {
            DashboardData d = new DashboardData();
            Id accountId = getCurrentAccountId();
            d.customerName = currentCustomerName();
            // The Customer ID is the customer's SAP code, as the mobile app shows it; left out until SAP has sent one
            d.customerId = sapCustomerCodeOf(accountId);
            d.dashboardDate = Datetime.now().format('dd MMM, yyyy');

            // One slide per project this customer has bought in, carrying that project's own photo
            d.heroSlides = heroSlidesOf(accountId);
 
            d.quickLinks = new List<DashQuickLink>{
                buildQuickLink('My Properties', 'myProperties', 'properties'),
                buildQuickLink('Construction Status', 'constructionStatus', 'construction'),
                buildQuickLink('My Documents', 'myDocuments', 'documents'),
                buildQuickLink('My Accounts', 'myAccounts', 'accounts')
            };
 
            // Both rings step through the same units
            List<Unit__c> units = handoverUnitsOf(accountId);
            d.supportData = openRequestsOf(accountId, units);
 
            d.handoverData = handoverSummaryOf(units);
 
            return d;
        } catch (Exception e) {
            throw buildAuraException('Unable to load dashboard data: ' + e.getMessage());
        }
    }
 
    // The signed-in customer's name. Experience Cloud hides an internal user's Name from portal users, so it is
    // built from the contact's own two name fields.
    private static String sapCustomerCodeOf(Id accountId) {
        if (accountId == null) {
            return '';
        }
        List<Account> customer = [SELECT SAP_Customer_Code__c FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1];
        return customer.isEmpty() ? '' : trimmedOrBlank(customer[0].SAP_Customer_Code__c);
    }

    private static String currentCustomerName() {
        List<User> me = [
            SELECT Contact.FirstName, Contact.LastName, FirstName, LastName
            FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
        ];
        if (me.isEmpty()) {
            return '';
        }
        String fromContact = me[0].Contact == null ? '' :
            (trimmedOrBlank(me[0].Contact.FirstName) + ' ' + trimmedOrBlank(me[0].Contact.LastName)).trim();
        if (String.isNotBlank(fromContact)) {
            return fromContact;
        }
        return (trimmedOrBlank(me[0].FirstName) + ' ' + trimmedOrBlank(me[0].LastName)).trim();
    }

    // The projects this customer has bought in, each with its own photos (the Projects page's source)
    private static List<DashHeroSlide> heroSlidesOf(Id accountId) {
        List<DashHeroSlide> slides = new List<DashHeroSlide>();
        if (accountId == null) {
            return slides;
        }
        Set<Id> projectIds = new Set<Id>();
        for (Opportunity booking : [
            SELECT Project__c FROM Opportunity
            WHERE AccountId = :accountId AND Project__c != null WITH SYSTEM_MODE LIMIT 200
        ]) {
            projectIds.add(booking.Project__c);
        }
        if (projectIds.isEmpty()) {
            return slides;
        }
        Map<Id, Project__c> projects = new Map<Id, Project__c>([
            SELECT Id, Name, Project_Type__c, Project_Location__c
            FROM Project__c WHERE Id IN :projectIds WITH SYSTEM_MODE ORDER BY Name
        ]);
        List<partnerWebPortalMarketingController.ProjectCard> cards =
            partnerWebPortalMarketingController.cardsFor(projects.values());
        Map<Id, String> photoUrls = photoUrlsOf(cards);
        Integer order = 1;
        for (partnerWebPortalMarketingController.ProjectCard card : cards) {
            Project__c project = projects.get(card.id);
            // One slide per photo, so the name and the picture always belong to the same project
            for (partnerWebPortalMarketingController.MediaFile file : card.images) {
                String url = photoUrls.get(file.id);
                if (String.isBlank(url)) {
                    continue;
                }
                slides.add(buildHeroSlide(card.id + '-' + order, card.name,
                    project == null ? null : project.Project_Type__c, url, order));
                order++;
            }
            if (card.images.isEmpty()) {
                // A project with no photo yet still gets its slide
                slides.add(buildHeroSlide(card.id + '-' + order, card.name,
                    project == null ? null : project.Project_Type__c, null, order));
                order++;
            }
        }
        return slides;
    }

    // The service requests of this customer that are not closed yet, in all and per unit
    private static DashSupportData openRequestsOf(Id accountId, List<Unit__c> units) {
        DashSupportData data = new DashSupportData();
        data.pendingCount = 0;
        data.status = 'Pending';
        data.progress = 0;
        data.units = new List<DashSupportUnit>();
        if (accountId == null) {
            return data;
        }
        Integer total = 0;
        Integer open = 0;
        Map<Id, Integer> totalByUnit = new Map<Id, Integer>();
        Map<Id, Integer> openByUnit = new Map<Id, Integer>();
        for (Case ticket : [
            SELECT Id, IsClosed, Unit__c FROM Case WHERE AccountId = :accountId WITH SYSTEM_MODE LIMIT 2000
        ]) {
            total++;
            Integer unitTotal = totalByUnit.get(ticket.Unit__c);
            totalByUnit.put(ticket.Unit__c, unitTotal == null ? 1 : unitTotal + 1);
            if (!ticket.IsClosed) {
                open++;
                Integer unitOpen = openByUnit.get(ticket.Unit__c);
                openByUnit.put(ticket.Unit__c, unitOpen == null ? 1 : unitOpen + 1);
            }
        }
        data.pendingCount = open;
        // The ring fills with the share of their requests still open
        data.progress = sharePercent(open, total);
        for (Unit__c unit : units) {
            Integer unitTotal = totalByUnit.get(unit.Id);
            Integer unitOpen = openByUnit.get(unit.Id);
            DashSupportUnit entry = new DashSupportUnit();
            entry.unitId = unit.Id;
            entry.projectName = projectNameOf(unit);
            entry.unitNumber = unit.Unit_Name_Code__c;
            entry.pendingCount = unitOpen == null ? 0 : unitOpen;
            entry.progress = sharePercent(entry.pendingCount, unitTotal == null ? 0 : unitTotal);
            data.units.add(entry);
        }
        return data;
    }

    private static Integer sharePercent(Integer part, Integer whole) {
        return whole == 0 ? 0 : Integer.valueOf(Math.round(100.0 * part / whole));
    }

    private static DashHeroSlide buildHeroSlide(String id, String title, String subtitle, String url, Integer ord) {
        DashHeroSlide s = new DashHeroSlide();
        s.id = id; s.title = title; s.subtitle = subtitle; s.imageUrl = url; s.displayOrder = ord;
        return s;
    }
 
    private static DashQuickLink buildQuickLink(String label, String page, String iconKey) {
        DashQuickLink q = new DashQuickLink();
        q.label = label; q.page = page; q.iconKey = iconKey;
        return q;
    }
 
    private static final String HANDOVER_TITLE = 'Handover (Checklist for Final Handing over)';
    private static final String HANDOVER_POINT_DONE = 'Completed';
    private static final String HANDOVER_POINT_OPEN = 'Pending';
    private static final String HANDOVER_ROOM_DONE = 'Completed';
    private static final String HANDOVER_ROOM_OPEN = 'In Rectification';
    private static final String HANDOVER_NO_ROOM = 'Unassigned';
    private static final String HANDOVER_RING_LABEL = 'Complete';

    /**
     * The handover checklist of one of the customer's units, as the mobile app shows it (API_HandoverChecklist): the
     * external QC answers on the unit's latest QC Request, one card per room, each point Completed or Pending with the
     * engineer's remarks. The picker lists every unit the customer has bought; propertyId is the unit's id, and the
     * first unit is shown when it is blank or not theirs.
     */
    @AuraEnabled
    public static HandoverPageData getHandoverData(String propertyId) {
        try {
            HandoverPageData data = new HandoverPageData();
            data.title = HANDOVER_TITLE;
            data.properties = new List<HandoverProperty>();
            data.checklistCards = new List<HandoverChecklistCard>();

            List<Unit__c> units = handoverUnitsOf(getCurrentAccountId());
            if (units.isEmpty()) {
                return data;
            }
            Unit__c chosen = units[0];
            Id wanted = unitIdOf(propertyId);
            for (Unit__c unit : units) {
                HandoverProperty option = new HandoverProperty();
                option.id = unit.Id;
                option.projectName = projectNameOf(unit);
                // Project and unit, so two units in one project are told apart in the picker
                option.name = String.isBlank(option.projectName)
                    ? unit.Unit_Name_Code__c : option.projectName + ' - ' + unit.Unit_Name_Code__c;
                option.unitTypes = picklistLabel(Unit__c.Unit_Type__c, unit.Unit_Type__c);
                data.properties.add(option);
                if (unit.Id == wanted) {
                    chosen = unit;
                }
            }
            for (HandoverProperty option : data.properties) {
                if (option.id == String.valueOf(chosen.Id)) {
                    data.selectedProperty = option;
                }
            }
            data.selectedProperty.imageUrl = firstProjectPhoto(projectIdOf(chosen));
            data.checklistCards = handoverCardsOf(handoverRoomsOf(new Set<Id>{ chosen.Id }).get(chosen.Id));
            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load handover data: ' + e.getMessage());
        }
    }

    // The units of this customer's bookings, by project and unit
    private static List<Unit__c> handoverUnitsOf(Id accountId) {
        if (accountId == null) {
            return new List<Unit__c>();
        }
        Set<Id> unitIds = new Set<Id>();
        for (Opportunity booking : [
            SELECT Unit__c FROM Opportunity WHERE AccountId = :accountId AND Unit__c != null WITH SYSTEM_MODE LIMIT 200
        ]) {
            unitIds.add(booking.Unit__c);
        }
        if (unitIds.isEmpty()) {
            return new List<Unit__c>();
        }
        return [
            SELECT Id, Unit_Name_Code__c, Unit_Type__c, Floor__r.Block__r.Project__c, Floor__r.Block__r.Project__r.Name
            FROM Unit__c
            WHERE Id IN :unitIds
            WITH SYSTEM_MODE
            ORDER BY Floor__r.Block__r.Project__r.Name, Unit_Name_Code__c
        ];
    }

    // The first photograph of a project, at an address a browser can open (blank when it has none)
    private static String firstProjectPhoto(Id projectId) {
        if (projectId == null) {
            return null;
        }
        List<Project__c> project = [
            SELECT Id, Name, Project_Type__c, Project_Location__c FROM Project__c WHERE Id = :projectId WITH SYSTEM_MODE LIMIT 1
        ];
        List<String> photos = project.isEmpty() ? null : projectPhotos(project).get(projectId);
        return photos == null || photos.isEmpty() ? null : photos[0];
    }

    // One point of a unit's handover checklist: the checklist question, the external QC answer to it (none for a
    // heading that was not answered itself) and the item it is listed under
    private class HandoverPoint {
        QC_Checklist_Questionnaire__c question;
        QC_Checklist_Responses__c answer;
        String item;
    }

    private class HandoverRoom {
        String name;
        List<HandoverPoint> points = new List<HandoverPoint>();
    }

    /**
     * Each unit's checklist, by unit, read as API_HandoverChecklist reads it: the unit's latest QC Request (QC belongs
     * to the unit), its answered questions and the parents they hang under, active questions only, in the inspection
     * order; one room per section, its civil items before its MEP items.
     */
    private static Map<Id, List<HandoverRoom>> handoverRoomsOf(Set<Id> unitIds) {
        Map<Id, List<HandoverRoom>> result = new Map<Id, List<HandoverRoom>>();
        if (unitIds == null || unitIds.isEmpty()) {
            return result;
        }
        Map<Id, Id> unitOfRequest = new Map<Id, Id>();
        Set<Id> unitsSeen = new Set<Id>();
        for (QC_Request__c request : [
            SELECT Id, Unit__c FROM QC_Request__c WHERE Unit__c IN :unitIds WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC
        ]) {
            if (unitsSeen.add(request.Unit__c)) {
                unitOfRequest.put(request.Id, request.Unit__c);
            }
        }
        if (unitOfRequest.isEmpty()) {
            return result;
        }
        // The answers, the last saved one winning for a question answered twice
        Map<Id, Map<Id, QC_Checklist_Responses__c>> answersByRequest = new Map<Id, Map<Id, QC_Checklist_Responses__c>>();
        Set<Id> questionIds = new Set<Id>();
        for (QC_Checklist_Responses__c answer : [
            SELECT QC_Request__c, QC_Checklist_Questionnaire__c, External_Completed__c, External_Remarks__c
            FROM QC_Checklist_Responses__c
            WHERE QC_Request__c IN :unitOfRequest.keySet() AND QC_Checklist_Questionnaire__c != null
            WITH SYSTEM_MODE
            ORDER BY LastModifiedDate ASC, Id ASC
        ]) {
            if (!answersByRequest.containsKey(answer.QC_Request__c)) {
                answersByRequest.put(answer.QC_Request__c, new Map<Id, QC_Checklist_Responses__c>());
            }
            answersByRequest.get(answer.QC_Request__c).put(answer.QC_Checklist_Questionnaire__c, answer);
            questionIds.add(answer.QC_Checklist_Questionnaire__c);
        }
        if (questionIds.isEmpty()) {
            return result;
        }
        Map<Id, QC_Checklist_Questionnaire__c> questions = new Map<Id, QC_Checklist_Questionnaire__c>([
            SELECT Id, Name, Parent_Question__c, Question__c, Question_Category__c, Question_Type__c, Row_Number__c,
                   Section__c, Display_Order__c, Item_order__c
            FROM QC_Checklist_Questionnaire__c
            WHERE Id IN :questionIds AND Is_Active__c = true
            WITH SYSTEM_MODE
        ]);
        Set<Id> parentIds = new Set<Id>();
        for (QC_Checklist_Questionnaire__c question : questions.values()) {
            if (question.Parent_Question__c != null && !questions.containsKey(question.Parent_Question__c)) {
                parentIds.add(question.Parent_Question__c);
            }
        }
        if (!parentIds.isEmpty()) {
            questions.putAll([
                SELECT Id, Name, Parent_Question__c, Question__c, Question_Category__c, Question_Type__c, Row_Number__c,
                       Section__c, Display_Order__c, Item_order__c
                FROM QC_Checklist_Questionnaire__c
                WHERE Id IN :parentIds AND Is_Active__c = true
                WITH SYSTEM_MODE
            ]);
        }
        for (Id requestId : unitOfRequest.keySet()) {
            Map<Id, QC_Checklist_Responses__c> answers = answersByRequest.get(requestId);
            if (answers == null) {
                continue;
            }
            Map<Id, QC_Checklist_Questionnaire__c> asked = new Map<Id, QC_Checklist_Questionnaire__c>();
            for (Id questionId : answers.keySet()) {
                QC_Checklist_Questionnaire__c question = questions.get(questionId);
                if (question != null) {
                    asked.put(question.Id, question);
                }
            }
            for (QC_Checklist_Questionnaire__c question : asked.values().clone()) {
                if (question.Parent_Question__c != null && questions.containsKey(question.Parent_Question__c)) {
                    asked.put(question.Parent_Question__c, questions.get(question.Parent_Question__c));
                }
            }
            result.put(unitOfRequest.get(requestId), roomsOf(inInspectionOrder(asked.values()), answers));
        }
        return result;
    }

    private static List<HandoverRoom> roomsOf(List<QC_Checklist_Questionnaire__c> ordered, Map<Id, QC_Checklist_Responses__c> answers) {
        Set<Id> present = new Map<Id, QC_Checklist_Questionnaire__c>(ordered).keySet();
        Map<Id, List<QC_Checklist_Questionnaire__c>> childrenOf = new Map<Id, List<QC_Checklist_Questionnaire__c>>();
        List<QC_Checklist_Questionnaire__c> topLevel = new List<QC_Checklist_Questionnaire__c>();
        for (QC_Checklist_Questionnaire__c question : ordered) {
            if (question.Parent_Question__c != null && present.contains(question.Parent_Question__c)) {
                if (!childrenOf.containsKey(question.Parent_Question__c)) {
                    childrenOf.put(question.Parent_Question__c, new List<QC_Checklist_Questionnaire__c>());
                }
                childrenOf.get(question.Parent_Question__c).add(question);
            } else {
                topLevel.add(question);
            }
        }
        List<HandoverRoom> rooms = new List<HandoverRoom>();
        Map<String, HandoverRoom> roomByName = new Map<String, HandoverRoom>();
        Map<String, List<String>> civilItems = new Map<String, List<String>>();
        Map<String, List<String>> mepItems = new Map<String, List<String>>();
        Map<String, List<HandoverPoint>> pointsOfItem = new Map<String, List<HandoverPoint>>();
        Map<String, String> titleOfItem = new Map<String, String>();
        for (QC_Checklist_Questionnaire__c top : topLevel) {
            String roomName = String.isBlank(top.Section__c) ? HANDOVER_NO_ROOM : top.Section__c.trim();
            if (!roomByName.containsKey(roomName)) {
                HandoverRoom room = new HandoverRoom();
                room.name = roomName;
                roomByName.put(roomName, room);
                rooms.add(room);
                civilItems.put(roomName, new List<String>());
                mepItems.put(roomName, new List<String>());
            }
            // Questions of one category in one room are one item, as in the app; a question with no category is its own
            String type = top.Question_Type__c == null ? '' : top.Question_Type__c;
            Boolean noCategory = String.isBlank(top.Question_Category__c);
            String key = roomName + '|' + type + '|' + (noCategory ? '~' + top.Id : top.Question_Category__c);
            if (!pointsOfItem.containsKey(key)) {
                pointsOfItem.put(key, new List<HandoverPoint>());
                titleOfItem.put(key, noCategory ? top.Question__c : top.Question_Category__c);
                if (type.containsIgnoreCase('MEP')) {
                    mepItems.get(roomName).add(key);
                } else {
                    civilItems.get(roomName).add(key);
                }
            }
            pointsOfItem.get(key).add(handoverPoint(top, answers, titleOfItem.get(key)));
            List<QC_Checklist_Questionnaire__c> children = childrenOf.get(top.Id);
            if (children != null) {
                for (QC_Checklist_Questionnaire__c child : children) {
                    pointsOfItem.get(key).add(handoverPoint(child, answers, titleOfItem.get(key)));
                }
            }
        }
        for (HandoverRoom room : rooms) {
            for (String key : civilItems.get(room.name)) {
                room.points.addAll(pointsOfItem.get(key));
            }
            for (String key : mepItems.get(room.name)) {
                room.points.addAll(pointsOfItem.get(key));
            }
        }
        return rooms;
    }

    private static HandoverPoint handoverPoint(QC_Checklist_Questionnaire__c question, Map<Id, QC_Checklist_Responses__c> answers, String item) {
        HandoverPoint point = new HandoverPoint();
        point.question = question;
        point.answer = answers.get(question.Id);
        point.item = item;
        return point;
    }

    // Display order, then item order, then name - the order of the inspection screen and the app
    private class InspectionOrder implements Comparable {
        QC_Checklist_Questionnaire__c question;
        InspectionOrder(QC_Checklist_Questionnaire__c question) {
            this.question = question;
        }
        public Integer compareTo(Object other) {
            QC_Checklist_Questionnaire__c that = ((InspectionOrder) other).question;
            Decimal a = question.Display_Order__c == null ? 999999999 : question.Display_Order__c;
            Decimal b = that.Display_Order__c == null ? 999999999 : that.Display_Order__c;
            if (a != b) {
                return a < b ? -1 : 1;
            }
            Decimal ia = question.Item_order__c == null ? 999999999 : question.Item_order__c;
            Decimal ib = that.Item_order__c == null ? 999999999 : that.Item_order__c;
            if (ia != ib) {
                return ia < ib ? -1 : 1;
            }
            return (question.Name == null ? '' : question.Name).compareTo(that.Name == null ? '' : that.Name);
        }
    }

    private static List<QC_Checklist_Questionnaire__c> inInspectionOrder(List<QC_Checklist_Questionnaire__c> questions) {
        List<InspectionOrder> wrapped = new List<InspectionOrder>();
        for (QC_Checklist_Questionnaire__c question : questions) {
            wrapped.add(new InspectionOrder(question));
        }
        wrapped.sort();
        List<QC_Checklist_Questionnaire__c> ordered = new List<QC_Checklist_Questionnaire__c>();
        for (InspectionOrder entry : wrapped) {
            ordered.add(entry.question);
        }
        return ordered;
    }

    // One card per room; a room with any answered point not yet completed is In Rectification
    private static List<HandoverChecklistCard> handoverCardsOf(List<HandoverRoom> rooms) {
        List<HandoverChecklistCard> cards = new List<HandoverChecklistCard>();
        if (rooms == null) {
            return cards;
        }
        for (HandoverRoom room : rooms) {
            HandoverChecklistCard card = new HandoverChecklistCard();
            card.displayOrder = cards.size() + 1;
            card.id = 'room-' + card.displayOrder;
            card.title = room.name;
            card.checklistItems = new List<HandoverChecklistItem>();
            Integer open = 0;
            for (HandoverPoint point : room.points) {
                Boolean done = point.answer != null && point.answer.External_Completed__c == true;
                if (point.answer != null && !done) {
                    open++;
                }
                HandoverChecklistItem line = new HandoverChecklistItem();
                line.id = point.question.Id;
                line.srNo = card.checklistItems.size() + 1;
                line.activity = point.item;
                line.description = String.isBlank(point.question.Row_Number__c)
                    ? point.question.Question__c : point.question.Row_Number__c.trim() + ' ' + point.question.Question__c;
                line.status = done ? HANDOVER_POINT_DONE : HANDOVER_POINT_OPEN;
                line.remarks = point.answer == null || point.answer.External_Remarks__c == null ? '' : point.answer.External_Remarks__c;
                card.checklistItems.add(line);
            }
            card.actionItemCount = open;
            card.description = open == 0 ? 'No action items required'
                : open + (open == 1 ? ' action item required' : ' action items required');
            card.status = open == 0 ? HANDOVER_ROOM_DONE : HANDOVER_ROOM_OPEN;
            card.statusClass = open == 0 ? 'completed' : 'inprogress';
            cards.add(card);
        }
        return cards;
    }

    /**
     * The dashboard's Handover ring, one entry per unit as the mobile app's dashboard (API_Dashboard): the share of the
     * unit's answered checklist points that external QC has completed. 0 with no status before any checklist exists.
     */
    private static DashHandoverSummary handoverSummaryOf(List<Unit__c> units) {
        DashHandoverSummary summary = new DashHandoverSummary();
        summary.percentage = 0;
        summary.status = HANDOVER_RING_LABEL;
        summary.units = new List<DashHandoverUnit>();
        if (units.isEmpty()) {
            return summary;
        }
        Map<Id, List<HandoverRoom>> roomsByUnit = handoverRoomsOf(new Map<Id, Unit__c>(units).keySet());
        for (Unit__c unit : units) {
            Integer answered = 0;
            Integer done = 0;
            List<HandoverRoom> rooms = roomsByUnit.get(unit.Id);
            for (HandoverRoom room : rooms == null ? new List<HandoverRoom>() : rooms) {
                for (HandoverPoint point : room.points) {
                    if (point.answer != null) {
                        answered++;
                        if (point.answer.External_Completed__c == true) {
                            done++;
                        }
                    }
                }
            }
            DashHandoverUnit entry = new DashHandoverUnit();
            entry.unitId = unit.Id;
            entry.projectName = projectNameOf(unit);
            entry.unitNumber = unit.Unit_Name_Code__c;
            entry.percentage = answered == 0 ? 0 : ((Decimal) done * 100 / answered).setScale(0, RoundingMode.HALF_UP).intValue();
            entry.status = answered == 0 ? null : (done == answered ? HANDOVER_ROOM_DONE : HANDOVER_ROOM_OPEN);
            summary.units.add(entry);
        }
        summary.percentage = summary.units[0].percentage;
        return summary;
    }

    // One CRM contact card: the CS Member of one opportunity. A project the customer has booked twice shows two.
    public class LetsTalkContact {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String phone;
        @AuraEnabled public String display;
        @AuraEnabled public String phoneUrl;
        // The unit this contact person looks after, shown above the name
        @AuraEnabled public String unit;
    }

    public class LetsTalkProject {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String propertyAddress;
        @AuraEnabled public String propertyMapUrl;
        @AuraEnabled public String email;
        @AuraEnabled public String emailUrl;
        @AuraEnabled public List<LetsTalkContact> crmContacts;
        @AuraEnabled public String corporateAddress;
        @AuraEnabled public String corporateMapUrl;
    }
    
    public class LetsTalkPageData {
        @AuraEnabled public String title;
        @AuraEnabled public String description;
        @AuraEnabled public String defaultProject;
        @AuraEnabled public List<LetsTalkProject> projects;
    }
    
    // The contact details of the projects this customer has an opportunity on: the dropdown lists those projects, and
    // each one shows its own address and email, the CS Member of every opportunity on it, and the company's address.
    @AuraEnabled
    public static LetsTalkPageData getLetsTalkPageData() {
        try {
            LetsTalkPageData data = new LetsTalkPageData();
            data.title = 'Let\u2019s Talk';
            data.description = 'Get in touch with John Keells Properties for any questions, assistance, or '
                + 'support you may need. Find the right contact details for your property, reach our team by '
                + 'email or phone, or locate our offices on the map. We\u2019re here to help and ensure you have '
                + 'a smooth and hassle-free experience. For any specific inquiries, please feel free to reach '
                + 'out to our team.';
            data.projects = letsTalkProjectsOf(getCurrentAccountId());
            data.defaultProject = data.projects.isEmpty() ? null : data.projects[0].id;
            return data;
        } catch (Exception e) {
            throw buildAuraException('Unable to load Lets Talk data: ' + e.getMessage());
        }
    }

    // One entry per project of the account's opportunities, in name order, each with a contact per opportunity
    private static List<LetsTalkProject> letsTalkProjectsOf(Id accountId) {
        List<LetsTalkProject> projects = new List<LetsTalkProject>();
        if (accountId == null) {
            return projects;
        }
        Map<Id, LetsTalkProject> byProject = new Map<Id, LetsTalkProject>();
        for (Opportunity booking : [
            SELECT Id, Project__c, Project__r.Name, Project__r.Email__c,
                Project__r.Project_Location__Street__s, Project__r.Project_Location__City__s,
                Project__r.Project_Location__PostalCode__s, Project__r.Project_Location__StateCode__s,
                Project__r.Project_Location__CountryCode__s,
                Project__r.Project_Location__Latitude__s, Project__r.Project_Location__Longitude__s,
                Project__r.Company__r.Name, Project__r.Company__r.Address__Street__s,
                Project__r.Company__r.Address__City__s, Project__r.Company__r.Address__PostalCode__s,
                Project__r.Company__r.Address__StateCode__s, Project__r.Company__r.Address__CountryCode__s,
                Project__r.Company__r.Address__Latitude__s, Project__r.Company__r.Address__Longitude__s,
                Unit__c, Unit__r.Unit_Name_Code__c,
                CS_Member__c, CS_Member__r.Name, CS_Member__r.FirstName, CS_Member__r.LastName,
                CS_Member__r.Phone, CS_Member__r.MobilePhone
            FROM Opportunity
            WHERE AccountId = :accountId AND Project__c != null
            WITH SYSTEM_MODE
            ORDER BY Project__r.Name, CreatedDate
        ]) {
            Project__c project = booking.Project__r;
            LetsTalkProject entry = byProject.get(booking.Project__c);
            if (entry == null) {
                entry = new LetsTalkProject();
                entry.id = booking.Project__c;
                entry.name = project.Name;
                entry.propertyAddress = joinNonBlank(new List<String>{
                    project.Project_Location__Street__s, project.Project_Location__City__s,
                    project.Project_Location__StateCode__s, project.Project_Location__PostalCode__s,
                    project.Project_Location__CountryCode__s
                });
                entry.propertyMapUrl = mapUrl(project.Project_Location__Latitude__s,
                    project.Project_Location__Longitude__s, entry.propertyAddress);
                entry.email = project.Email__c;
                entry.emailUrl = String.isBlank(project.Email__c) ? null : 'mailto:' + project.Email__c;
                entry.crmContacts = new List<LetsTalkContact>();
                if (project.Company__c != null) {
                    Company__c company = project.Company__r;
                    entry.corporateAddress = joinNonBlank(new List<String>{
                        company.Name, company.Address__Street__s, company.Address__City__s,
                        company.Address__StateCode__s, company.Address__PostalCode__s, company.Address__CountryCode__s
                    });
                    entry.corporateMapUrl = mapUrl(company.Address__Latitude__s, company.Address__Longitude__s,
                        entry.corporateAddress);
                }
                byProject.put(entry.id, entry);
                projects.add(entry);
            }
            // The CS Member of this opportunity; a project booked twice shows both
            if (booking.CS_Member__c != null) {
                String phone = String.isNotBlank(booking.CS_Member__r.MobilePhone)
                    ? booking.CS_Member__r.MobilePhone : booking.CS_Member__r.Phone;
                LetsTalkContact contact = new LetsTalkContact();
                contact.id = booking.Id;
                contact.unit = booking.Unit__c == null ? null : booking.Unit__r.Unit_Name_Code__c;
                // Experience Cloud hides an internal user's Name from portal users (it answers "User<18 digits>"),
                // so the name is built from the first and last name, with Name only as a fallback
                String fullName = (trimmedOrBlank(booking.CS_Member__r.FirstName) + ' '
                    + trimmedOrBlank(booking.CS_Member__r.LastName)).trim();
                contact.name = String.isNotBlank(fullName) ? fullName : booking.CS_Member__r.Name;
                contact.phone = phone;
                contact.display = String.isBlank(phone) ? contact.name : contact.name + ' : ' + phone;
                contact.phoneUrl = String.isBlank(phone) ? null : 'tel:' + phone.replaceAll('[^0-9+]', '');
                entry.crmContacts.add(contact);
            }
        }
        return projects;
    }

    // The first of these with something in it
    private static String firstNonBlank(List<String> values) {
        for (String value : values) {
            if (String.isNotBlank(value)) {
                return value.trim();
            }
        }
        return null;
    }

    // An address line typed with its own comma must not read "Vauxhall Street,, Colombo"
    private static String withoutTrailingComma(String value) {
        if (String.isBlank(value)) {
            return value;
        }
        String text = value.trim();
        while (text.endsWith(',')) {
            text = text.substring(0, text.length() - 1).trim();
        }
        return text;
    }

    private static String trimmedOrBlank(String value) {
        return value == null ? '' : value.trim();
    }

    // Google Maps at the exact point when the project or company has one, otherwise at the address text
    private static String mapUrl(Decimal latitude, Decimal longitude, String address) {
        if (latitude != null && longitude != null) {
            return 'https://maps.google.com/?q=' + latitude + ',' + longitude;
        }
        return String.isBlank(address) ? null : 'https://maps.google.com/?q=' + EncodingUtil.urlEncode(address, 'UTF-8');
    }

    // ======================================================================================================
    // PROFILE PAGE  (was CustomerPortalProfileController, merged 2026-10-19 so the portal has one controller)
    // ======================================================================================================


    // What the page shows; the methods that change something answer with it again
    public class Profile {
        @AuraEnabled public String firstName;
        @AuraEnabled public String lastName;
        @AuraEnabled public String fullName;
        @AuraEnabled public String email;
        @AuraEnabled public String phoneCountryCode;
        @AuraEnabled public String phoneNumber;
        @AuraEnabled public String department;
        @AuraEnabled public String username;
        // The account's picture as a data: URL ('data:image/jpeg;base64,...'), or null for the page's default avatar
        @AuraEnabled public String photoUrl;
        @AuraEnabled public Boolean hasPhoto;
        // True when Salesforce keeps the login's old email until the customer confirms the new one (it emails them a link)
        @AuraEnabled public Boolean emailPending;
    }

    @TestVisible private static final String NOT_SIGNED_IN = 'Your session has ended. Please log in again.';
    @TestVisible private static final String NOT_A_CUSTOMER = 'This portal is only for John Keells Properties customers.';
    @TestVisible private static final String FIRST_NAME_REQUIRED = 'Enter your first name.';
    @TestVisible private static final String FIRST_NAME_TOO_LONG = 'Your first name can have at most 40 characters.';
    @TestVisible private static final String LAST_NAME_REQUIRED = 'Enter your last name.';
    @TestVisible private static final String LAST_NAME_TOO_LONG = 'Your last name can have at most 80 characters.';
    @TestVisible private static final String EMAIL_REQUIRED = 'Enter your email address.';
    @TestVisible private static final String EMAIL_TOO_LONG = 'Your email address can have at most 80 characters.';
    @TestVisible private static final String EMAIL_INVALID = 'Enter a valid email address.';
    @TestVisible private static final String COUNTRY_CODE_INVALID = 'Choose the country code of your phone number.';
    @TestVisible private static final String PHONE_REQUIRED = 'Enter your phone number.';
    @TestVisible private static final String PHONE_INVALID = 'Enter a valid phone number of 6 to 15 digits.';
    @TestVisible private static final String DEPARTMENT_TOO_LONG = 'Your department can have at most 80 characters.';
    @TestVisible private static final String PROFILE_NOT_SAVED = 'Your profile could not be saved right now. Please try again.';
    @TestVisible private static final String PICTURE_REQUIRED = 'Choose a photo to upload.';
    @TestVisible private static final String PICTURE_WRONG_TYPE = 'Your photo must be a JPEG or PNG image.';
    @TestVisible private static final String PICTURE_TOO_BIG = 'Your photo must be 2 MB or smaller.';
    @TestVisible private static final String PICTURE_NOT_SAVED = 'Your photo could not be saved right now. Please try again.';
    @TestVisible private static final String PASSWORD_REQUIRED = 'Enter your current password, your new password and the confirmation.';
    @TestVisible private static final String PASSWORD_MISMATCH = 'The new password and the confirmation do not match.';
    @TestVisible private static final String PASSWORD_TOO_WEAK = 'Your new password must have at least 8 characters, with at least one letter and one number.';
    @TestVisible private static final String PASSWORD_SAME = 'Your new password must be different from your current password.';
    @TestVisible private static final String PASSWORD_NOT_CHANGED = 'Your password could not be changed. Check your current password, and choose a new password you have not used recently.';

    private static final Integer MAX_FIRST_NAME = 40;
    private static final Integer MAX_LAST_NAME = 80;
    private static final Integer MAX_EMAIL = 80;
    private static final Integer MAX_DEPARTMENT = 80;
    // The customer profile's password policy: at least 8 characters, letters and numbers mixed, none of the last 3
    private static final Integer MIN_PASSWORD = 8;
    // The country codes the page offers (the org's country list has Sri Lanka, India and the US); Sri Lanka is the default
    private static final String DEFAULT_COUNTRY_CODE = '94';
    private static final List<String> COUNTRY_CODES = new List<String>{ '94', '91', '1' };
    private static final Pattern EMAIL_PATTERN = Pattern.compile('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$');
    private static final Pattern PHONE_DIGITS = Pattern.compile('^[0-9]{6,15}$');
    private static final Pattern PHONE_WITH_CODE = Pattern.compile('^\\+([0-9]{1,3})[ -]+(.*)$');
    private static final Pattern LETTER = Pattern.compile('[A-Za-z]');
    private static final Pattern DIGIT = Pattern.compile('[0-9]');

    @TestVisible private static final String PICTURE_TITLE = 'Profile Picture';
    private static final Set<String> PICTURE_TYPES = new Set<String>{ 'image/jpeg', 'image/jpg', 'image/png' };
    // Room for the start of a data: URL ('data:image/jpeg;base64,'), which the page may send in front of the picture
    private static final Integer MAX_DATA_URL_PREFIX = 64;
    // The page sends the picture resized to 512 px; this is the most this method takes
    @TestVisible private static Integer maxPictureBytes = 2 * 1024 * 1024;
    // Pictures up to this size travel inline to the page; a larger one (possible only when someone replaced the file in
    // Salesforce) shows the default avatar
    @TestVisible private static Integer maxInlineBytes = 1536 * 1024;
    private static final Map<String, String> MIME_TYPES = new Map<String, String>{
        'JPG' => 'image/jpeg', 'JPEG' => 'image/jpeg', 'PNG' => 'image/png', 'GIF' => 'image/gif'
    };
    // The account's link to its picture: everybody who can see the account can view the file and nobody can change it
    // through the account (Viewer), for customers as well as internal users (AllUsers). The customer who uploads it owns
    // the file, so they can always replace it.
    private static final String SHARE_VIEWER = 'V';
    private static final String VISIBLE_TO_ALL = 'AllUsers';

    // Site.changePassword; tests replace it, because a test has no site session
    public virtual class SitePasswordChange {
        public virtual PageReference changePassword(String newPassword, String verifyNewPassword, String oldPassword) {
            return Site.changePassword(newPassword, verifyNewPassword, oldPassword);
        }
    }

    @TestVisible
    private static SitePasswordChange sitePasswords = new SitePasswordChange();

    // Not cacheable: the page shows what is saved now, also right after a change
    @AuraEnabled
    public static Profile getProfile() {
        return profileOf(currentCustomer().Id, null);
    }

    // Saves the details on the customer's contact and on their login. The login gets a new email only when it differs:
    // Salesforce may then keep the old one until the customer confirms the new address (emailPending).
    @AuraEnabled
    public static Profile updateProfile(String firstName, String lastName, String email, String phoneCountryCode, String phoneNumber, String department) {
        User me = currentCustomer();
        String givenName = trimmed(firstName);
        String familyName = trimmed(lastName);
        String mail = trimmed(email);
        String code = trimmed(phoneCountryCode).removeStart('+').trim();
        String phone = trimmed(phoneNumber).replaceAll('[\\s-]', '');
        String dept = trimmed(department);
        if (String.isBlank(givenName)) {
            throw userError(FIRST_NAME_REQUIRED);
        }
        if (givenName.length() > MAX_FIRST_NAME) {
            throw userError(FIRST_NAME_TOO_LONG);
        }
        if (String.isBlank(familyName)) {
            throw userError(LAST_NAME_REQUIRED);
        }
        if (familyName.length() > MAX_LAST_NAME) {
            throw userError(LAST_NAME_TOO_LONG);
        }
        if (String.isBlank(mail)) {
            throw userError(EMAIL_REQUIRED);
        }
        if (mail.length() > MAX_EMAIL) {
            throw userError(EMAIL_TOO_LONG);
        }
        if (!EMAIL_PATTERN.matcher(mail).matches()) {
            throw userError(EMAIL_INVALID);
        }
        if (!COUNTRY_CODES.contains(code)) {
            throw userError(COUNTRY_CODE_INVALID);
        }
        if (String.isBlank(phone)) {
            throw userError(PHONE_REQUIRED);
        }
        if (!PHONE_DIGITS.matcher(phone).matches()) {
            throw userError(PHONE_INVALID);
        }
        if (dept.length() > MAX_DEPARTMENT) {
            throw userError(DEPARTMENT_TOO_LONG);
        }
        String mobile = '+' + code + ' ' + phone;

        Contact person = new Contact(
            Id = me.ContactId,
            FirstName = givenName,
            LastName = familyName,
            Email = mail,
            MobilePhone = mobile,
            Department = String.isBlank(dept) ? null : dept
        );
        // A customer correcting their own details is never stopped by a duplicate alert
        Database.DMLOptions options = new Database.DMLOptions();
        options.DuplicateRuleHeader.allowSave = true;
        person.setOptions(options);
        // Only these login fields: they may be saved together with the contact (no mixed DML)
        User login = new User(Id = me.Id, FirstName = givenName, LastName = familyName, MobilePhone = mobile);
        if (!mail.equalsIgnoreCase(me.Email)) {
            login.Email = mail;
        }
        // The profile shows the account's phone, so a new number goes onto the account too
        Id accountId = [SELECT AccountId FROM Contact WHERE Id = :me.ContactId WITH SYSTEM_MODE LIMIT 1].AccountId;
        Savepoint beforeSave = Database.setSavepoint();
        try {
            update as system person;
            if (accountId != null) {
                Account customerAccount = new Account(Id = accountId, Phone = mobile);
                Database.DMLOptions accountOptions = new Database.DMLOptions();
                accountOptions.DuplicateRuleHeader.allowSave = true;
                customerAccount.setOptions(accountOptions);
                update as system customerAccount;
            }
            update as system login;
        } catch (DmlException e) {
            Database.rollback(beforeSave);
            System.debug(LoggingLevel.ERROR, 'Customer Portal profile not saved: ' + dmlTypeOf(e) + ' ' + dmlFieldsOf(e));
            throw userError(dmlTypeOf(e) == StatusCode.INVALID_EMAIL_ADDRESS ? EMAIL_INVALID : PROFILE_NOT_SAVED);
        }
        return profileOf(me.Id, mail);
    }

    // Saves the picture as the account's profile picture file and points the account's field at it. base64Data is the
    // picture's Base64 text (a 'data:image/...;base64,' start is allowed); only JPEG and PNG pictures are taken.
    @AuraEnabled
    public static Profile uploadProfilePicture(String base64Data, String fileName, String contentType) {
        User me = currentCustomer();
        if (String.isBlank(base64Data)) {
            throw userError(PICTURE_REQUIRED);
        }
        if (!PICTURE_TYPES.contains(trimmed(contentType).toLowerCase())) {
            throw userError(PICTURE_WRONG_TYPE);
        }
        // The most Base64 text a picture of maxPictureBytes takes, checked before anything is copied or decoded
        Integer maxLength = ((maxPictureBytes + 2) / 3) * 4;
        if (base64Data.length() > maxLength + MAX_DATA_URL_PREFIX) {
            throw userError(PICTURE_TOO_BIG);
        }
        // The large values are let go as soon as they are not needed, so a big picture stays within the Apex heap
        String data = base64Data;
        base64Data = null;
        if (data.startsWith('data:')) {
            data = data.substringAfter(',');
        }
        if (String.isBlank(data)) {
            throw userError(PICTURE_REQUIRED);
        }
        if (data.length() > maxLength) {
            throw userError(PICTURE_TOO_BIG);
        }
        // What the bytes really are, whatever the name or type says
        String extension = imageExtension(data);
        if (extension == null) {
            throw userError(PICTURE_WRONG_TYPE);
        }
        Blob picture;
        try {
            picture = EncodingUtil.base64Decode(data);
        } catch (Exception e) {
            throw userError(PICTURE_WRONG_TYPE);
        }
        data = null;
        if (picture.size() > maxPictureBytes) {
            throw userError(PICTURE_TOO_BIG);
        }
        Id accountId = me.Contact.AccountId;
        Savepoint beforePicture = null;
        try {
            // One savepoint over both: a failed account update must not leave the file behind without the account
            // pointing at it
            beforePicture = Database.setSavepoint();
            Id documentId = savePicture(accountId, picture, fileNameFor(fileName, extension));
            update as system new Account(Id = accountId, Profile_Picture_Document_Id__c = documentId);
        } catch (DmlException e) {
            if (beforePicture != null) {
                Database.rollback(beforePicture);
            }
            System.debug(LoggingLevel.ERROR, 'Customer Portal profile picture not saved: ' + dmlTypeOf(e) + ' ' + dmlFieldsOf(e));
            throw userError(PICTURE_NOT_SAVED);
        }
        picture = null;
        return profileOf(me.Id, null);
    }

    // Changes the customer's password through the site, as Salesforce's own Change Password page does. The rules here are
    // the page's; Salesforce applies its password policy as well. The passwords are never logged.
    @AuraEnabled
    public static void changePassword(String oldPassword, String newPassword, String confirmPassword) {
        User me = currentCustomer();
        if (String.isBlank(oldPassword) || String.isBlank(newPassword) || String.isBlank(confirmPassword)) {
            throw userError(PASSWORD_REQUIRED);
        }
        if (!newPassword.equals(confirmPassword)) {
            throw userError(PASSWORD_MISMATCH);
        }
        if (newPassword.length() < MIN_PASSWORD || !LETTER.matcher(newPassword).find() || !DIGIT.matcher(newPassword).find()) {
            throw userError(PASSWORD_TOO_WEAK);
        }
        if (newPassword.equals(oldPassword)) {
            throw userError(PASSWORD_SAME);
        }
        Datetime changedBefore = lastPasswordChange(me.Id);
        PageReference answer;
        try {
            answer = sitePasswords.changePassword(newPassword, confirmPassword, oldPassword);
        } catch (Exception e) {
            System.debug(LoggingLevel.INFO, 'Customer Portal password not changed: ' + e.getTypeName() + ' '
                + withoutPasswords(e.getMessage(), new List<String>{ oldPassword, newPassword, confirmPassword }));
            throw userError(PASSWORD_NOT_CHANGED);
        }
        // Salesforce answers with the page to open next. Without one the password counts as changed only when the login
        // shows a new password change.
        if (answer == null && lastPasswordChange(me.Id) == changedBefore) {
            throw userError(PASSWORD_NOT_CHANGED);
        }
    }

    // The account's profile picture as a data: URL of its latest version, or null when it has none, the file is gone or
    // is larger than maxInlineBytes. Also used for the avatar in the portal's header (CustomerPortalController).
    public static String photoUrlFor(Id accountId) {
        if (accountId == null) {
            return null;
        }
        try {
            List<Account> accounts = [SELECT Profile_Picture_Document_Id__c FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1];
            Id documentId = accounts.isEmpty() ? null : documentIdOf(accounts[0].Profile_Picture_Document_Id__c);
            // Only a file of this account: an Id typed into the field by mistake never shows another customer's file
            if (documentId == null || !isOnAccount(documentId, accountId)) {
                return null;
            }
            List<ContentVersion> latest = [
                SELECT Id, FileType, ContentSize
                FROM ContentVersion
                WHERE ContentDocumentId = :documentId AND IsLatest = true
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (latest.isEmpty() || latest[0].ContentSize == null || latest[0].ContentSize > maxInlineBytes) {
                return null;
            }
            String mimeType = MIME_TYPES.get(trimmed(latest[0].FileType).toUpperCase());
            if (mimeType == null) {
                return null;
            }
            // The bytes are let go before the URL is put together: at most about 4 MB of heap for a 1.5 MB picture
            Blob bytes = [SELECT VersionData FROM ContentVersion WHERE Id = :latest[0].Id WITH SYSTEM_MODE LIMIT 1].VersionData;
            String encoded = EncodingUtil.base64Encode(bytes);
            bytes = null;
            return 'data:' + mimeType + ';base64,' + encoded;
        } catch (Exception e) {
            // The header and the page show the default avatar rather than fail
            System.debug(LoggingLevel.ERROR, 'Customer Portal profile picture not read: ' + e.getTypeName() + ' ' + e.getMessage());
            return null;
        }
    }

    // The signed-in customer's login with their contact and account; anybody else is refused
    private static User currentCustomer() {
        if (UserInfo.getUserType() == 'Guest') {
            throw userError(NOT_SIGNED_IN);
        }
        if (!CustomerPortalLoginController.isCustomer()) {
            throw userError(NOT_A_CUSTOMER);
        }
        return [SELECT Id, Email, ContactId, Contact.AccountId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1];
    }

    // The page's data: the contact's details (the login's where the contact has none), the login's username and the
    // account's picture. requestedEmail is the email just saved, to tell whether the login still has its old one.
    private static Profile profileOf(Id userId, String requestedEmail) {
        User login = [
            SELECT Username, FirstName, LastName, Email, MobilePhone,
                Contact.FirstName, Contact.LastName, Contact.Email, Contact.MobilePhone, Contact.Department, Contact.AccountId,
                Contact.Account.Phone
            FROM User
            WHERE Id = :userId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        Contact person = login.Contact;
        Profile result = new Profile();
        result.firstName = firstFilled(person.FirstName, login.FirstName);
        result.lastName = firstFilled(person.LastName, login.LastName);
        result.fullName = (trimmed(result.firstName) + ' ' + trimmed(result.lastName)).trim();
        result.email = firstFilled(person.Email, login.Email);
        // The phone on the customer's account first (the number the CRM team keeps), then the contact's mobile
        String accountPhone = person.Account == null ? null : person.Account.Phone;
        List<String> phone = splitPhone(firstFilled(accountPhone, firstFilled(person.MobilePhone, login.MobilePhone)));
        result.phoneCountryCode = phone[0];
        result.phoneNumber = phone[1];
        result.department = person.Department;
        result.username = login.Username;
        result.photoUrl = photoUrlFor(person.AccountId);
        result.hasPhoto = result.photoUrl != null;
        // Still waiting for confirmation: the contact already carries the new address while the login keeps the
        // confirmed one, so a reload still shows the note
        result.emailPending = (requestedEmail != null && !requestedEmail.equalsIgnoreCase(login.Email))
            || (String.isNotBlank(person.Email) && String.isNotBlank(login.Email) && !person.Email.equalsIgnoreCase(login.Email));
        return result;
    }

    // A new version of the account's picture file when it has one, otherwise a new file on the account; returns the
    // file's ContentDocument Id
    private static Id savePicture(Id accountId, Blob picture, String pathOnClient) {
        // The file belongs to the account's owner, as the Partner Portal registration saves its uploads. A file saved
        // by the community user itself is refused outside a site session (the platform stamps ContentVersion.NetworkId
        // from the membership: INSUFFICIENT_ACCESS_ON_CROSS_REFERENCE_ENTITY: [NetworkId]).
        Id ownerId = [SELECT OwnerId FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1].OwnerId;
        Id documentId = currentPictureId(accountId);
        if (documentId != null) {
            Savepoint beforeVersion = Database.setSavepoint();
            try {
                insert as system new ContentVersion(
                    ContentDocumentId = documentId,
                    Title = PICTURE_TITLE,
                    PathOnClient = pathOnClient,
                    VersionData = picture,
                    OwnerId = ownerId,
                    ReasonForChange = 'New profile picture from the Customer Portal'
                );
                ensureAccountLink(documentId, accountId);
                return documentId;
            } catch (DmlException e) {
                // For example a file somebody else owns that the customer may not change: a new file takes its place
                Database.rollback(beforeVersion);
                System.debug(LoggingLevel.WARN, 'Customer Portal profile picture: new file instead of a version of ' + documentId + ' (' + dmlTypeOf(e) + ')');
            }
        }
        // Saved on the account: Salesforce links the file to it
        ContentVersion firstVersion = new ContentVersion(
            Title = PICTURE_TITLE,
            PathOnClient = pathOnClient,
            VersionData = picture,
            FirstPublishLocationId = accountId,
            OwnerId = ownerId
        );
        // NetworkId is deliberately not set: a customer community user may not set it (INSUFFICIENT_ACCESS_ON_
        // CROSS_REFERENCE_ENTITY), and the file does not need it — the account link below makes it visible
        insert as system firstVersion;
        documentId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :firstVersion.Id WITH SYSTEM_MODE LIMIT 1].ContentDocumentId;
        ensureAccountLink(documentId, accountId);
        return documentId;
    }

    // The picture file the account points to, when that file still exists and belongs to the account
    private static Id currentPictureId(Id accountId) {
        Account account = [SELECT Profile_Picture_Document_Id__c FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1];
        Id documentId = documentIdOf(account.Profile_Picture_Document_Id__c);
        if (documentId == null || !isOnAccount(documentId, accountId)) {
            return null;
        }
        return documentId;
    }

    // Whether the file is linked to the account (a deleted file has no links)
    private static Boolean isOnAccount(Id documentId, Id accountId) {
        return [
            SELECT COUNT()
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :documentId AND LinkedEntityId = :accountId
            WITH SYSTEM_MODE
        ] > 0;
    }

    // The account's link to the file as SHARE_VIEWER / VISIBLE_TO_ALL describe: made when it is missing, opened up to
    // customers when only internal users see it (internal users see it either way, so that change may fail quietly)
    @TestVisible
    private static void ensureAccountLink(Id documentId, Id accountId) {
        List<ContentDocumentLink> links = [
            SELECT Id, Visibility
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :documentId AND LinkedEntityId = :accountId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (links.isEmpty()) {
            insert as system new ContentDocumentLink(
                ContentDocumentId = documentId,
                LinkedEntityId = accountId,
                ShareType = SHARE_VIEWER,
                Visibility = VISIBLE_TO_ALL
            );
        } else if (links[0].Visibility != VISIBLE_TO_ALL) {
            links[0].Visibility = VISIBLE_TO_ALL;
            try {
                update as system links[0];
            } catch (DmlException e) {
                System.debug(LoggingLevel.WARN, 'Customer Portal profile picture link not opened to customers: ' + dmlTypeOf(e));
            }
        }
    }

    // The ContentDocument Id in the account's field, or null for anything else
    private static Id documentIdOf(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id documentId = Id.valueOf(value.trim());
            return documentId.getSObjectType() == ContentDocument.SObjectType ? documentId : null;
        } catch (Exception e) {
            return null;
        }
    }

    // 'jpg' or 'png' from the first bytes of the picture (FF D8 FF, or the PNG signature), otherwise null
    private static String imageExtension(String data) {
        if (data.startsWith('/9j/')) {
            return 'jpg';
        }
        if (data.startsWith('iVBORw0KGgo')) {
            return 'png';
        }
        return null;
    }

    // The name the file keeps in Salesforce: the customer's file name without folders or unusual characters, with the
    // extension of what was really sent (Salesforce takes the file type from it)
    @TestVisible
    private static String fileNameFor(String fileName, String extension) {
        String name = trimmed(fileName).left(255);
        if (name.contains('/')) {
            name = name.substringAfterLast('/');
        }
        if (name.contains('\\')) {
            name = name.substringAfterLast('\\');
        }
        if (name.contains('.')) {
            name = name.substringBeforeLast('.');
        }
        name = name.replaceAll('[^A-Za-z0-9 ._-]', '_').trim().left(80);
        return (String.isBlank(name) ? 'profile-picture' : name) + '.' + extension;
    }

    // { country code, number } from a saved Mobile: '+94 771234567' as this page saves it, a known code written without a
    // space, or '00' for '+'. Anything else is Sri Lanka's code with all the digits as the number.
    @TestVisible
    private static List<String> splitPhone(String value) {
        String phone = trimmed(value);
        if (phone.startsWith('00')) {
            phone = '+' + phone.substring(2);
        }
        if (phone.startsWith('+')) {
            Matcher withCode = PHONE_WITH_CODE.matcher(phone);
            if (withCode.matches()) {
                return COUNTRY_CODES.contains(withCode.group(1))
                    ? new List<String>{ withCode.group(1), digitsOf(withCode.group(2)) }
                    : new List<String>{ DEFAULT_COUNTRY_CODE, digitsOf(phone) };
            }
            String digits = digitsOf(phone);
            for (String code : COUNTRY_CODES) {
                if (digits.startsWith(code)) {
                    return new List<String>{ code, digits.substring(code.length()) };
                }
            }
        }
        // Account phones are often saved without the "+" ("94771234567"): a number longer than a local one that
        // starts with a known code carries that code
        String plain = digitsOf(phone);
        if (plain.length() >= 11) {
            for (String code : COUNTRY_CODES) {
                if (plain.startsWith(code)) {
                    return new List<String>{ code, plain.substring(code.length()) };
                }
            }
        }
        return new List<String>{ DEFAULT_COUNTRY_CODE, plain };
    }

    private static Datetime lastPasswordChange(Id userId) {
        return [SELECT LastPasswordChangeDate FROM User WHERE Id = :userId WITH SYSTEM_MODE LIMIT 1].LastPasswordChangeDate;
    }

    // A message for the debug log with every password replaced
    private static String withoutPasswords(String message, List<String> passwords) {
        String text = message == null ? '' : message;
        for (String password : passwords) {
            if (String.isNotEmpty(password)) {
                text = text.replace(password, '***');
            }
        }
        return text;
    }

    // The failure Salesforce reported for the first row; a DmlException without rows (a mixed DML message, say) would
    // make getDmlType(0) throw, which would hide the message the page is about to show
    private static StatusCode dmlTypeOf(DmlException e) {
        return e.getNumDml() > 0 ? e.getDmlType(0) : null;
    }

    private static List<String> dmlFieldsOf(DmlException e) {
        return e.getNumDml() > 0 ? e.getDmlFieldNames(0) : new List<String>();
    }

    private static String digitsOf(String value) {
        return value == null ? '' : value.replaceAll('[^0-9]', '');
    }

    private static String firstFilled(String preferred, String fallback) {
        return String.isNotBlank(preferred) ? preferred : fallback;
    }

    private static String trimmed(String value) {
        return value == null ? '' : value.trim();
    }

    // AuraHandledException only exposes its text to Apex callers (and tests) when setMessage is also called
    private static AuraHandledException userError(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }

    // ======================================================================================================
    // PROJECTS PAGE (was CustomerPortalProjectController, merged 2026-10-19)
    // ======================================================================================================

    // Messages this class shows or sends
    @TestVisible private static final String CUSTOMER_PORTAL_LOGIN_REQUIRED = 'Please log in to the portal to see the projects.';


    // Active projects with the photos of their "Project Images" folder
    @AuraEnabled
    public static List<partnerWebPortalMarketingController.ProjectCard> getProjects() {
        requireLogin();
        // With the status, so the page shows the Current / Upcoming Projects tabs of Figma p16-p17
        return partnerWebPortalMarketingController.cardsFor([
            SELECT Id, Name, Project_Location__c, Project_Status__c
            FROM Project__c
            WHERE Active__c = true
            WITH SYSTEM_MODE
            ORDER BY Name
            LIMIT 50
        ]);
    }

    // The whole page of an active project: photos, amenities, configurations with their price sheets, documents
    @AuraEnabled
    public static partnerWebPortalMarketingController.ProjectDetail getProjectDetails(Id projectId) {
        requireLogin();
        partnerWebPortalMarketingController.ProjectDetail detail = partnerWebPortalMarketingController.detailsOf(projectId);
        if (detail != null) {
            detail.slab = slabOf(projectId);
        }
        return detail;
    }

    // "G+12": the ground floor and the project's other floors, as the mobile app shows it (API_ProjectDetails);
    // blank for a project with no floors yet
    private static String slabOf(Id projectId) {
        Integer floors = [SELECT COUNT() FROM Floor__c WHERE Block__r.Project__c = :projectId WITH SYSTEM_MODE];
        return floors > 0 ? 'G+' + floors : null;
    }

    private static void requireLogin() {
        if (isGuest()) {
            throw userError(CUSTOMER_PORTAL_LOGIN_REQUIRED);
        }
    }

    // Tests set this to act as a guest or as a logged-in user
    @TestVisible
    private static Boolean guestOverride;

    private static Boolean isGuest() {
        return guestOverride != null ? guestOverride : UserInfo.getUserType() == 'Guest';
    }

}