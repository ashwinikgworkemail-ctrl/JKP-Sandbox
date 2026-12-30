@RestResource(urlMapping='/api/v1/projects/*')
global without sharing class API_ProjectDetails {

    private static final String UNIT_AVAILABLE = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available');

    @HttpGet
    global static void getProjectDetails() {
        RestRequest request   = RestContext.request;
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            ProjectDetailsResponse result = buildProjectDetailsResponse(request);
            response.statusCode   = result.statusCode;
            response.responseBody = Blob.valueOf(JSON.serialize(result));
        } catch (Exception e) {
            System.debug('Error in API_ProjectDetails.getProjectDetails ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_ProjectDetails', 'getProjectDetails', e, null, 'SFA - SFDC');
            response.statusCode   = 500;
            response.responseBody = Blob.valueOf(JSON.serialize(createResponse(false, 500, 'An unexpected error occurred while retrieving project details', null)));
        }
    }

    private static ProjectDetailsResponse buildProjectDetailsResponse(RestRequest request) {
        try {
            String projectIdentifier = extractProjectIdentifier(request);
            if (String.isBlank(projectIdentifier)) {
                return createResponse(false, 400, 'Project id is required', null);
            }
            projectIdentifier = projectIdentifier.trim();

            Project__c project = getProjectByIdentifier(projectIdentifier);
            if (project == null) {
                return createResponse(false, 404, 'Project not found', null);
            }
            Address location = project.Project_Location__c;

            ProjectWrapper projectData = new ProjectWrapper();
            projectData.id          = String.valueOf(project.Id);
            projectData.name        = project.Name;
            projectData.city        = location != null ? location.getCity() : null;
            projectData.status      = project.Project_Status__c;
            projectData.media       = getMediaForProject(project.Id);
            projectData.stats       = buildStats(project);
            projectData.description = project.Description__c;
            projectData.specs       = buildSpecs(project);
            projectData.amenities   = getAmenitiesForProject(project.Id);
            // Both brochure addresses are the same short-lived link now. SharePoint's own viewer asks for a Microsoft
            // 365 sign-in, so there is no viewer address an app user could ever open.
            projectData.brochureUrl         = getBrochureUrlForProject(project.Id);
            projectData.brochureDownloadUrl = projectData.brochureUrl;
            projectData.updatedAt   = formatDateTime(project.LastModifiedDate);

            return createResponse(true, 200, 'Project details retrieved successfully', projectData);
        } catch (Exception e) {
            System.debug('Error in API_ProjectDetails.buildProjectDetailsResponse ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_ProjectDetails', 'buildProjectDetailsResponse', e, null, 'SFA - SFDC');
            return createResponse(false, 500, 'An unexpected error occurred while retrieving project details', null);
        }
    }

    private static String extractProjectIdentifier(RestRequest request) {
        String requestUri = request != null && request.requestURI != null ? request.requestURI : '';
        List<String> uriSegments = requestUri.split('/');
        Integer projectsIndex = uriSegments.indexOf('projects');
        return projectsIndex >= 0 && projectsIndex + 1 < uriSegments.size() ? uriSegments[projectsIndex + 1] : null;
    }

    private static Project__c getProjectByIdentifier(String projectIdentifier) {
        if (!isValidSalesforceId(projectIdentifier)) {
            return null;
        }
        List<Project__c> matchedProjects = [SELECT Id, Name, Project_Status__c, Possession__c, Description__c, Project_Type__c, Project_Area__c, LastModifiedDate, Project_Location__c FROM Project__c WHERE Id = :projectIdentifier WITH SYSTEM_MODE LIMIT 1];
        return matchedProjects.isEmpty() ? null : matchedProjects[0];
    }

    private static List<MediaWrapper> getMediaForProject(Id projectId) {
        List<MediaWrapper> mediaItems = new List<MediaWrapper>();

        List<Sub_Document__c> mediaFiles = [SELECT Id, Name, Item_Id__c FROM Sub_Document__c WHERE Document__r.Project__c = :projectId and Document__r.Name = 'Project Images' WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC];
        // Every picture in one ask. The link stored on the record opens only for somebody signed in to the client's
        // Microsoft 365, which an app user is not, so each view gets its own short-lived address.
        Map<Id, String> mediaUrlById = SharePointLinks.urlsFor(mediaFiles);

        // Thumbnails are only needed for the videos, fetched together in one call
        List<Sub_Document__c> videoFiles = new List<Sub_Document__c>();
        for (Sub_Document__c file : mediaFiles) {
            if (isVideoFile(file.Name)) {
                videoFiles.add(file);
            }
        }
        Map<Id, String> thumbUrlById = videoFiles.isEmpty() ? new Map<Id, String>() : SharePointLinks.thumbnailUrlsFor(videoFiles);

        for (Sub_Document__c subDocument : mediaFiles) {
            MediaWrapper mediaItem = new MediaWrapper();
            mediaItem.id       = String.valueOf(subDocument.Id);
            mediaItem.url      = mediaUrlById.get(subDocument.Id);
            mediaItem.video    = isVideoFile(subDocument.Name);
            mediaItem.thumbUrl = mediaItem.video ? thumbUrlById.get(subDocument.Id) : null;
            mediaItems.add(mediaItem);
        }
        return mediaItems;
    }

    private static Boolean isVideoFile(String fileName) {
        if (String.isBlank(fileName) || !fileName.contains('.')) {
            return false;
        }
        String extension = fileName.substringAfterLast('.').toLowerCase();
        Set<String> videoExtensions = new Set<String>{ 'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v' };
        return videoExtensions.contains(extension);
    }

    private static List<StatWrapper> buildStats(Project__c project) {
        List<StatWrapper> stats = new List<StatWrapper>();
        stats.add(buildStat('LKR', formatStartingPrice(getLowestStartingPrice(project.Id))));
        stats.add(buildStat('Possession Date', project.Possession__c));
        stats.add(buildStat('Homes Left', getHomesLeftCount(project.Id)));
        return stats;
    }

    private static StatWrapper buildStat(String label, Object value) {
        StatWrapper stat = new StatWrapper();
        stat.label = label;
        stat.value = value;
        return stat;
    }

    private static List<SpecWrapper> buildSpecs(Project__c project) {
        List<SpecWrapper> specs = new List<SpecWrapper>();
        specs.add(buildSpec('Area', project.Project_Area__c != null ? project.Project_Area__c + ' sq. Ft' : null));
        specs.add(buildSpec('Slab', getSlabLabel(project.Id)));
        specs.add(buildSpec('Type', project.Project_Type__c));
        specs.add(buildSpec('Type', getUnitTypesLabel(project.Id)));
        specs.add(buildSpec('Tenants', 'All'));
        specs.add(buildSpec('Availability', project.Project_Status__c));
        return specs;
    }

    private static SpecWrapper buildSpec(String label, Object value) {
        SpecWrapper spec = new SpecWrapper();
        spec.label = label;
        spec.value = value;
        return spec;
    }

    private static String formatStartingPrice(Decimal price) {
        if (price == null) {
            return null;
        }
        Decimal millions = price.divide(1000000, 2, System.RoundingMode.HALF_UP);
        return millions.toPlainString() + ' Million Onwards';
    }

    private static Decimal getLowestStartingPrice(Id projectId) {
        List<Project_Configuration__c> cheapestConfigurations = [SELECT Id, Starting_Price__c FROM Project_Configuration__c WHERE Project__c = :projectId AND Starting_Price__c != null WITH SYSTEM_MODE ORDER BY Starting_Price__c ASC LIMIT 1];
        return cheapestConfigurations.isEmpty() ? null : cheapestConfigurations[0].Starting_Price__c;
    }

    private static Integer getHomesLeftCount(Id projectId) {
        return [SELECT COUNT() FROM Unit__c WHERE Floor__r.Block__r.Project__c = :projectId AND Status__c = :UNIT_AVAILABLE WITH SYSTEM_MODE];
    }

    private static String getSlabLabel(Id projectId) {
        Integer floorCount = [SELECT COUNT() FROM Floor__c WHERE Block__r.Project__c = :projectId WITH SYSTEM_MODE];
        return floorCount > 0 ? 'G+' + floorCount : null;
    }

    private static String getUnitTypesLabel(Id projectId) {
        Pattern leadingNumber = Pattern.compile('^\\s*(\\d+(?:\\.\\d+)?)');
        Map<String, Decimal> bedroomCountByKey = new Map<String, Decimal>();
        Set<String> otherTypes = new Set<String>();

        for (Project_Configuration__c configuration : [
            SELECT Id, Unit_Type__c
            FROM Project_Configuration__c
            WHERE Project__c = :projectId AND Unit_Type__c != null WITH SYSTEM_MODE
        ]) {
            String unitType = configuration.Unit_Type__c.trim();
            Matcher matcher = leadingNumber.matcher(unitType);
            if (matcher.find()) {
                Decimal count = Decimal.valueOf(matcher.group(1)).stripTrailingZeros();
                bedroomCountByKey.put(count.toPlainString(), count);
            } else if (String.isNotBlank(unitType)) {
                otherTypes.add(unitType);
            }
        }

        List<String> parts = new List<String>();

        List<String> sortedOtherTypes = new List<String>(otherTypes);
        sortedOtherTypes.sort();
        parts.addAll(sortedOtherTypes);

        if (!bedroomCountByKey.isEmpty()) {
            List<Decimal> sortedCounts = bedroomCountByKey.values();
            sortedCounts.sort();

            List<String> countLabels = new List<String>();
            for (Decimal count : sortedCounts) {
                countLabels.add(count.toPlainString());
            }

            String joinedCounts;
            if (countLabels.size() == 1) {
                joinedCounts = countLabels[0];
            } else {
                String last = countLabels.remove(countLabels.size() - 1);
                joinedCounts = String.join(countLabels, ', ') + ' & ' + last;
            }
            parts.add(joinedCounts + ' BR');
        }

        return parts.isEmpty() ? null : String.join(parts, ', ');
    }

    private static List<AmenityWrapper> getAmenitiesForProject(Id projectId) {
        List<AmenityWrapper> amenities = new List<AmenityWrapper>();

        for (Amenties__c amenity : [SELECT Id, Icon__c, Type__c FROM Amenties__c WHERE Project__c = :projectId WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC]) {
            AmenityWrapper amenityItem = new AmenityWrapper();
            amenityItem.icon  = amenity.Icon__c;
            amenityItem.label = amenity.Type__c;
            amenities.add(amenityItem);
        }
        return amenities;
    }

    private static String getBrochureUrlForProject(Id projectId) {
        for (Sub_Document__c subDocument : [SELECT Id, Name, Item_Id__c FROM Sub_Document__c WHERE Name != null AND Item_Id__c != null AND Document__r.Name = 'Project Documents' and Document__r.Project__c = :projectId  WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC]) {
            if (subDocument.Name.toLowerCase().contains('brochure')) {
                // only the brochure is asked for, not every project document
                return SharePointLinks.urlFor(subDocument);
            }
        }
        return null;
    }

    private static Boolean isValidSalesforceId(String recordId) {
        try {
            Id.valueOf(recordId);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static String formatDateTime(Datetime value) {
        return value == null ? null : value.format('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'', 'UTC');
    }

    private static ProjectDetailsResponse createResponse(Boolean isSuccess, Integer httpStatusCode, String message, ProjectWrapper data) {
        ProjectDetailsResponse apiResponse = new ProjectDetailsResponse();
        apiResponse.success    = isSuccess;
        apiResponse.statusCode = httpStatusCode;
        apiResponse.message    = message;
        apiResponse.data       = data;
        return apiResponse;
    }

    public class ProjectDetailsResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public ProjectWrapper data;
    }

    public class ProjectWrapper {
        public String id;
        public String name;
        public String city;
        public String status;
        public List<MediaWrapper> media;
        public List<StatWrapper> stats;
        public String description;
        public List<SpecWrapper> specs;
        public List<AmenityWrapper> amenities;
        public String brochureUrl;
        public String brochureDownloadUrl;
        public String updatedAt;
    }

    public class MediaWrapper {
        public String id;
        public String url;
        public Boolean video;
        public String thumbUrl;
    }

    public class StatWrapper {
        public String label;
        public Object value;
    }

    public class SpecWrapper {
        public String label;
        public Object value;
    }

    public class AmenityWrapper {
        public String icon;
        public String label;
    }
}