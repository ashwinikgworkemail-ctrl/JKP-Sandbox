/**
 * SW 26 - the SPA signing appointment. One Event on the booking ("SPA Signing") carries the date, time and
 * venue, with the invitees: the customer (the booking's contact), Customer Service (whoever schedules it),
 * Sales (the booking's owner) and Legal (Head_Legal). Scheduling again moves the same Event and tells every
 * invitee: the staff by notification, the customer by email from the CS org-wide address, logged on the booking.
 *
 * The Schedule SPA Signing task cannot be completed without this Event (OpportunitySalesFlow.whatIsStillMissing).
 * Used by the Next Action screen (opportunityTaskAction) and the spaSigningSchedule component for a later reschedule.
 */
public with sharing class SpaSigningSchedule {

    public static final String EVENT_SUBJECT = 'SPA Signing';
    private static final List<String> ROLE_LEGAL = new List<String>{ 'Head_Legal' };

    public class Invitee {
        @AuraEnabled public String role;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean missing;
    }

    public class Signing {
        @AuraEnabled public Id eventId;
        @AuraEnabled public Datetime startAt;
        @AuraEnabled public Datetime endAt;
        @AuraEnabled public String venue;
        @AuraEnabled public String notes;
        @AuraEnabled public List<Invitee> invitees;
    }

    /** The current appointment, if any, and who will be invited. */
    @AuraEnabled
    public static Signing getSigning(Id opportunityId) {
        try {
            Opportunity opp = booking(opportunityId);
            Signing result = new Signing();
            Event existing = currentEvent(opportunityId);
            if (existing != null) {
                result.eventId = existing.Id;
                result.startAt = existing.StartDateTime;
                result.endAt = existing.EndDateTime;
                result.venue = existing.Location;
                result.notes = existing.Description;
            }
            Id contactId = customerContact(opp);
            Id legal = OpportunitySalesFlow.userForRoles(ROLE_LEGAL);
            Map<Id, String> names = namesOf(new Set<Id>{ opp.OwnerId, legal, contactId, UserInfo.getUserId() });
            result.invitees = new List<Invitee>{
                invitee('Customer', names.get(contactId)),
                invitee('Customer Service', names.get(UserInfo.getUserId())),
                invitee('Sales', names.get(opp.OwnerId)),
                invitee('Legal', names.get(legal))
            };
            return result;
        } catch (Exception e) {
            throw new AuraHandledException('The signing details could not be loaded: ' + e.getMessage());
        }
    }

    /**
     * Schedules the signing, or moves it. Returns what could not be done for the customer (no contact
     * with an email, or no sender), so the screen can say so; the appointment is saved regardless.
     */
    @AuraEnabled
    public static String schedule(Id opportunityId, Datetime startAt, Datetime endAt, String venue, String notes) {
        if (startAt == null || String.isBlank(venue)) {
            throw new AuraHandledException('Give the date, time and venue of the signing.');
        }
        if (endAt == null) {
            endAt = startAt.addHours(1);
        }
        if (endAt <= startAt) {
            throw new AuraHandledException('The signing must end after it starts.');
        }
        if (startAt < Datetime.now()) {
            throw new AuraHandledException('The signing cannot be scheduled in the past.');
        }
        Savepoint sp = Database.setSavepoint();
        try {
            Opportunity opp = booking(opportunityId);
            Event existing = currentEvent(opportunityId);
            Boolean moved = existing != null;
            Event ev = moved ? existing : new Event(WhatId = opportunityId, Subject = EVENT_SUBJECT, OwnerId = UserInfo.getUserId());
            ev.StartDateTime = startAt;
            ev.EndDateTime = endAt;
            ev.Location = venue.trim().left(255);
            ev.Description = notes;
            upsert ev;

            Id contactId = customerContact(opp);
            Id legal = OpportunitySalesFlow.userForRoles(ROLE_LEGAL);
            Set<Id> invited = new Set<Id>{ opp.OwnerId, contactId, legal };
            invited.remove(null);
            invited.remove(ev.OwnerId);   // the organiser is on the Event already
            Set<Id> already = new Set<Id>();
            for (EventRelation r : [SELECT RelationId FROM EventRelation WHERE EventId = :ev.Id AND IsInvitee = true]) {
                already.add(r.RelationId);
            }
            List<EventRelation> toAdd = new List<EventRelation>();
            for (Id who : invited) {
                if (!already.contains(who)) {
                    toAdd.add(new EventRelation(EventId = ev.Id, RelationId = who, IsInvitee = true));
                }
            }
            if (!toAdd.isEmpty()) {
                insert toAdd;
            }

            String whenText = startAt.format('EEE, MMM d, yyyy h:mm a', UserInfo.getTimeZone().getID());
            String title = moved ? 'SPA signing moved' : 'SPA signing scheduled';
            String body = 'The SPA signing for ' + opp.Name + ' is ' + (moved ? 'now ' : '') + 'on ' + whenText + ' at ' + ev.Location + '.';
            for (Id staff : new Set<Id>{ opp.OwnerId, legal, ev.OwnerId }) {
                if (staff != null && staff != UserInfo.getUserId()) {
                    OpportunitySalesFlow.notify(title, body, opportunityId, staff);
                }
            }
            return emailCustomer(opp, contactId, moved, whenText, ev.Location, notes);
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        } catch (Exception e) {
            Database.rollback(sp);
            throw new AuraHandledException('The signing could not be scheduled: ' + e.getMessage());
        }
    }

    /** Bookings with a signing appointment, for the Schedule SPA Signing gate. */
    public static Set<Id> scheduled(Set<Id> opportunityIds) {
        Set<Id> result = new Set<Id>();
        for (Event ev : [
            SELECT WhatId FROM Event
            WHERE WhatId IN :opportunityIds AND Subject = :EVENT_SUBJECT AND Location != null
            WITH SYSTEM_MODE
        ]) {
            result.add(ev.WhatId);
        }
        return result;
    }

    // ------------------------------------------------------------ helpers

    private static String emailCustomer(Opportunity opp, Id contactId, Boolean moved, String whenText, String venue, String notes) {
        Id sender = OpportunityDepositStage.csFromAddress();
        if (sender == null) {
            return 'The customer was not emailed: the CS sender address (label Sales_CS_From_Address) is not set up. Tell the customer directly.';
        }
        if (contactId == null) {
            return 'The customer was not emailed: the booking has no contact with an email address. Tell the customer directly.';
        }
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        m.setOrgWideEmailAddressId(sender);
        m.setTargetObjectId(contactId);
        m.setWhatId(opp.Id);
        m.setSaveAsActivity(true);
        m.setSubject((moved ? 'Revised: ' : '') + 'Signing of your Sale and Purchase Agreement - ' + opp.Name);
        List<String> lines = new List<String>{
            'Dear ' + (opp.Account == null ? 'Customer' : opp.Account.Name) + ',',
            '',
            moved ? 'The signing of your Sale and Purchase Agreement has been moved. The new appointment is:'
                  : 'We are pleased to invite you to sign your Sale and Purchase Agreement:',
            '',
            'Date and time: ' + whenText,
            'Venue: ' + venue
        };
        if (String.isNotBlank(notes)) {
            lines.add('Notes: ' + notes);
        }
        lines.addAll(new List<String>{ '', 'Please bring your original NIC or passport.', '', 'Yours sincerely,', 'John Keells Properties' });
        m.setPlainTextBody(String.join(lines, '\n'));
        try {
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ m });
            return null;
        } catch (Exception e) {
            return 'The customer was not emailed (' + e.getMessage() + '). Tell the customer directly.';
        }
    }

    private static Opportunity booking(Id opportunityId) {
        List<Opportunity> found = [
            SELECT Id, Name, OwnerId, AccountId, Account.Name FROM Opportunity WHERE Id = :opportunityId WITH SYSTEM_MODE
        ];
        if (found.isEmpty()) {
            throw new AuraHandledException('This booking no longer exists.');
        }
        return found[0];
    }

    private static Event currentEvent(Id opportunityId) {
        List<Event> found = [
            SELECT Id, StartDateTime, EndDateTime, Location, Description, OwnerId FROM Event
            WHERE WhatId = :opportunityId AND Subject = :EVENT_SUBJECT
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    private static Id customerContact(Opportunity opp) {
        Map<Id, Id> accountByOpp = new Map<Id, Id>();
        if (opp.AccountId != null) {
            accountByOpp.put(opp.Id, opp.AccountId);
        }
        return OpportunityDepositStage.customerContacts(new Set<Id>{ opp.Id }, accountByOpp).get(opp.Id);
    }

    private static Map<Id, String> namesOf(Set<Id> ids) {
        ids.remove(null);
        Map<Id, String> result = new Map<Id, String>();
        for (User u : [SELECT Id, Name FROM User WHERE Id IN :ids WITH SYSTEM_MODE]) {
            result.put(u.Id, u.Name);
        }
        for (Contact c : [SELECT Id, Name FROM Contact WHERE Id IN :ids WITH SYSTEM_MODE]) {
            result.put(c.Id, c.Name);
        }
        return result;
    }

    private static Invitee invitee(String role, String name) {
        Invitee i = new Invitee();
        i.role = role;
        i.name = name == null ? 'Not found' : name;
        i.missing = name == null;
        return i;
    }
}