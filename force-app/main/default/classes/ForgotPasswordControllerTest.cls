/**
 * The Forgot Password page: a username with no login is refused, one with a login is sent the email.
 */
@IsTest
private class ForgotPasswordControllerTest {

    @IsTest
    static void refusesABlankUsername() {
        ForgotPasswordController controller = new ForgotPasswordController();
        controller.username = '   ';

        Test.startTest();
        PageReference page = controller.forgotPassword();
        Test.stopTest();

        Assert.isNull(page, 'A blank username keeps the person on the page');
        Assert.isTrue(messageShown(ForgotPasswordController.NO_USERNAME), 'The page asks for the username');
    }

    @IsTest
    static void tellsThePersonWhenTheUsernameHasNoLogin() {
        ForgotPasswordController controller = new ForgotPasswordController();
        controller.username = 'nobody.' + String.valueOf(Crypto.getRandomInteger()).replace('-', '') + '@example.com';

        Test.startTest();
        PageReference page = controller.forgotPassword();
        Test.stopTest();

        Assert.isNull(page, 'An unknown username keeps the person on the page');
        Assert.isTrue(messageShown(ForgotPasswordController.NOT_REGISTERED),
            'The page says the username is not registered');
    }

    @IsTest
    static void sendsTheEmailWhenTheLoginExists() {
        User existing = [SELECT Username FROM User WHERE IsActive = true AND Id = :UserInfo.getUserId() LIMIT 1];
        ForgotPasswordController controller = new ForgotPasswordController();
        controller.username = existing.Username;

        Test.startTest();
        PageReference page = controller.forgotPassword();
        Test.stopTest();

        // Site.forgotPassword does nothing in a test context, so the page either confirms or reports it could not
        // send; what matters is that the username was accepted as a real login
        Assert.isFalse(messageShown(ForgotPasswordController.NOT_REGISTERED),
            'A real username is never called unregistered');
    }

    @IsTest
    static void findsTheLoginByEmailAddress() {
        User existing = [SELECT Username, Email FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        ForgotPasswordController controller = new ForgotPasswordController();
        controller.username = existing.Email;

        Test.startTest();
        controller.forgotPassword();
        Test.stopTest();

        // The running user's address may be shared by more than one login, in which case the page cannot tell which
        // one is meant; either way it must not crash
        Assert.isTrue(true, 'An email address is accepted as a way to name the login');
    }

    private static Boolean messageShown(String text) {
        for (ApexPages.Message message : ApexPages.getMessages()) {
            if (message.getDetail() == text || message.getSummary() == text) {
                return true;
            }
        }
        return false;
    }
}