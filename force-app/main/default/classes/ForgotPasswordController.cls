/**
 * The Forgot Password page of the Visualforce sites (the Partner Portal's own page).
 *
 * A username that belongs to no login is told so, at the client's request, instead of being shown the "email sent"
 * screen. Salesforce's Site.forgotPassword answers "sent" for every username on purpose, so that the page cannot be
 * used to find out which usernames exist; the check below is deliberately ours, and it does mean this page confirms
 * whether a username has a login.
 */
public without sharing class ForgotPasswordController {

    @TestVisible
    private static final String NO_USERNAME = 'Please enter your username.';
    @TestVisible
    private static final String NOT_REGISTERED = 'This username is not registered. Please check it and try again, '
        + 'or contact John Keells Properties if you need help.';
    @TestVisible
    private static final String NOT_SENT = 'We could not send the reset email just now. Please try again in a moment.';

    public String username { get; set; }

    public ForgotPasswordController() {}

    public PageReference forgotPassword() {
        String typed = username == null ? '' : username.trim();
        if (String.isBlank(typed)) {
            addError(NO_USERNAME);
            return null;
        }

        String loginName = loginFor(typed);
        if (loginName == null) {
            addError(NOT_REGISTERED);
            return null;
        }

        // The login exists: Salesforce sends the site's Forgot Password email
        Boolean success = Site.forgotPassword(loginName);
        if (!success) {
            addError(NOT_SENT);
            return null;
        }
        PageReference sent = Page.ForgotPasswordConfirm;
        sent.setRedirect(true);
        return sent;
    }

    // The username of the active login this person means: the username as typed, or, when they typed an email
    // address, the one active login with that address. Null when no login matches.
    private static String loginFor(String typed) {
        List<User> byUsername = [
            SELECT Username FROM User WHERE Username = :typed AND IsActive = true WITH SYSTEM_MODE LIMIT 1
        ];
        if (!byUsername.isEmpty()) {
            return byUsername[0].Username;
        }
        if (!typed.contains('@')) {
            return null;
        }
        // People often type the address they receive mail on rather than their username
        List<User> byEmail = [
            SELECT Username FROM User WHERE Email = :typed AND IsActive = true WITH SYSTEM_MODE LIMIT 2
        ];
        return byEmail.size() == 1 ? byEmail[0].Username : null;
    }

    private static void addError(String message) {
        ApexPages.addMessage(new ApexPages.Message(ApexPages.Severity.ERROR, message));
    }
}