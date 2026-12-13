# jamfStatus
![GitHub release (latest by date)](https://img.shields.io/github/v/release/jamf/jamfStatus?display_name=tag) ![GitHub all releases](https://img.shields.io/github/downloads/jamf/jamfStatus/total) ![GitHub latest release](https://img.shields.io/github/downloads/jamf/jamfStatus/latest/total)
 ![GitHub issues](https://img.shields.io/github/issues-raw/jamf/jamfStatus) ![GitHub closed issues](https://img.shields.io/github/issues-closed-raw/jamf/jamfStatus) ![GitHub pull requests](https://img.shields.io/github/issues-pr-raw/jamf/jamfStatus) ![GitHub closed pull requests](https://img.shields.io/github/issues-pr-closed-raw/jamf/jamfStatus)
 
Download: [jamfStatus](https://github.com/jamf/jamfStatus/releases/latest/download/jamfStatus.zip)

**Version:** 3.3.2
**Owner:** Russell Collis

## Installation
Install with the signed and notarized package `jamfStatus-<version>.pkg`. Double-click it, or deploy it with Jamf Pro or another MDM. The package:

- Installs jamfStatus.app into /Applications.
- Installs an all-users LaunchAgent (/Library/LaunchAgents/com.jamf.cloudmonitor.plist) so jamfStatus starts at login.
- Quits any running copy before upgrading and starts the new version once installed.

The package is signed with a Developer ID Installer certificate and notarized by Apple, so Gatekeeper allows it on any Mac running macOS 13 or later. The app's bundle identifier is `com.russcollis.jamfStatus` and the package identifier is `com.russcollis.jamfStatus.pkg`.

### Building the package
On a Mac with the Developer ID Application and Developer ID Installer certificates (team UM5LY5579J) and a `notary` notarytool keychain profile:

```
./localOnly/build-distribution-pkg.sh
```

The script builds the Release app, signs it with the hardened runtime, builds a signed distribution package, notarizes and staples it, and checks it with `spctl`. The output is `localOnly/jamfStatus-<version>.pkg`.

The application submits basic hardware, OS, and jamfStatus application usage to [TelemetryDeck](https://telemetrydeck.com) by default. The data is sent anonymously and can be disabled by clicking 'Opt out of analytics' from the 'About...' window.

Keep an eye on the status of Jamf Cloud with jamfStatus.  The app will place an icon in the menu bar to reflect the current cloud status, and can monitor notifications and health status for multiple Jamf Pro instances.

<img src="./jamfStatus/images/menubar.png" alt="menu bar" width="200" />
<p>
An alert window will be displayed as the cloud status changes.  You can configure how the alert window display refreshes, either at every status check or only when the status changes.

For minor Jamf Cloud issues something similar to the following be displayed.

<img src="./jamfStatus/images/alert.png" alt="alert" width="700" />

For major Jamf Cloud issues something similar to the following be displayed.

<img src="./jamfStatus/images/major.png" alt="alert" width="700" />

Access Preferences from the menu bar icon.  Here you'll be able to set the following:<br>
- Polling interval.<br>
- Whether the alert window is displayed at every polling interval or only when the status changes.<br>
- How the menubar icon is displayed.  Minimizing will place a thin transparent icon in the menubar.<br>
- Use of a LaunchAgent, to automatically start the app when logging in.<br>
- One or more Jamf Pro instances to monitor. Use the + and − buttons under the instance list to add or remove instances. For each instance you can set an optional display name, the server URL, and either a local user account or API client. Credentials are verified when you click Add/Save and are stored in the keychain. A green or red light next to each instance shows whether jamfStatus can connect to it. Keyboard shortcuts for copy/paste do not function, however you can right-click a field to paste URL, username, API client...<br>
- Most notification can be viewed using an account with no permissions set in Jamf Pro.  Using an account with ready-only on all objects ensure you'll see all notifications. If your cloud server does not utilize the standard HTTPS port (443) be sure to include the port you use in the URL.

<img src="./jamfStatus/images/generalPref.png" alt="General" width="300px" />
<img src="./jamfStatus/images/serverPref.png" alt="Server" width="300px" />
<img src="./jamfStatus/images/analyticsPref.png" alt="Analytics" width="300px" /><br><br><br>

There are two different menu bar icon styles to choose from.  One uses colors to indicate the status and the other uses slashes.<br><br>
            <div style="margin-left: 55px;">
               <table>
                  <tr>
                    <th>Status</th>
                    <td>minor</td>
                    <td>major</td>
                    <td>minor</td>
                    <td>major</td>
                  </tr>
                  <tr>
                    <th>Icon</th>
                    <td><img src="./jamfStatus/images/minor1.png" id="Image2" alt=""></th>
                     <td><img src="./jamfStatus/images/major1.png" id="Image2" alt=""></th>
                        <td><img src="./jamfStatus/images/minor2.png" id="Image2" alt=""></th>
                           <td><img src="./jamfStatus/images/major2.png" id="Image2" alt=""></th>
                  </tr>
                </table></div><br>

Each configured instance is listed in the menu with a status light (🟢 connected, 🔴 unable to connect). Click an instance to open it in your browser.

Notifications, if any, will appear after the next polling cycle once the information has been entered. Notifications are listed directly under the instance they belong to, and the instance's light and the menu bar icon turn red while it has notifications.

### Notification alerts

A popup listing outstanding notifications, grouped by server, is displayed every 15 minutes. Each server can be handled independently:

- **Acknowledge** stops the popup for that server's current notifications. Each notification is shown once per Jamf Pro version: once acknowledged it stays quiet, even if it briefly drops out of Jamf Pro and comes back, or a countdown in the title changes (for example "Expiring In 30 days" becoming "29 days"). When the server is upgraded to a new Jamf Pro version, outstanding notifications alert once more. A new notification will display the popup again.
- **Certificate notifications** (expiring, expired or revoked certificates) are the exception: acknowledging one quiets it for the rest of the day, and it alerts again the next day until the certificate is dealt with.
- **Ignore 1 Hour** snoozes that server for an hour while other servers continue to alert.
- **Acknowledge All** / **Ignore All for 1 Hour** handle every listed server at once.

<img src="./jamfStatus/images/instanceAlert.png" alt="Notification alert" width="500" />

Acknowledged notifications remain listed in the menu, marked green, and no longer turn the instance or menu bar icon red. Click any notification in the menu, or choose Notifications…, to open the popup and review or acknowledge them.

<img src="./jamfStatus/images/instanceAlertAcknowledged.png" alt="Acknowledged notifications" width="500" />

<img src="./jamfStatus/images/notifications.png" alt="Preferences" width="600" />

### Expiry Watch

Expiry Watch counts down to every renewal that can take out the fleet if it's missed, for each configured server:

| Renewal | Source |
| --- | --- |
| APNs push certificate | Jamf Pro's push certificate notification (the API doesn't publish this date), or a date you enter |
| ABM / ADE server tokens | `GET /api/v1/device-enrollments` (`tokenExpirationDate`) |
| VPP (Apps and Books) tokens | `GET /api/v1/volume-purchasing-locations` |
| Jamf built-in CA | `GET /api/v1/pki/certificate-authority/active` (`notAfter`) |
| SSO (SAML) signing certificate | `GET /api/v2/sso/cert` (`keystoreDetails.expiration`) |
| LDAP / Cloud Identity Provider certificates | `GET /api/v2/cloud-ldaps/{id}/keystore` |
| API client secrets and anything else | Reminders you enter in Settings › Expiry Watch |

Each renewal is colour-coded: 🟢 more than 60 days, 🟡 60 days or less, 🟠 30 days or less, 🔴 7 days or less, ⛔️ expired. A popup appears when a renewal enters the 60, 30 and 7 day bands, then every day from 7 days until it is renewed. Each server in the menu has an **Expiry Watch** submenu beneath it, grouped into the colour bands with the most urgent first. Its light shows the most urgent band: green until something is within 60 days, then yellow, orange and red. **Expiry Watch…** opens a window listing everything by server. By default, renewals due within 30 days also turn the menu bar icon yellow (7 days or less turns it red).

Dates are read from Jamf Pro every 6 hours (or with the refresh button). If a date can't be read through the API, for example because the account lacks a privilege, Jamf Pro's own expiry notification is used instead. For full coverage the account or API client needs read access to Automated Device Enrollment, Volume Purchasing Locations, PKI, SSO Settings and Cloud Identity Providers.

In Settings › Expiry Watch you can turn the feature off, choose which renewals to watch, keep the menu bar icon from changing, and add reminders. Jamf Pro API client secrets don't expire on their own, so add your rotation date as a reminder. Adding the APNs certificate's exact date gives you the 60 and 30 day warnings before Jamf Pro starts notifying.

The health status can also be viewed for Jamf Cloud hosted instances. The status displays the percent of incoming requests that are successful. When more than one instance is configured, use the picker at the top of the window to choose which instance to view.

<img src="./jamfStatus/images/healthStatusMenu.png" alt="Health Status" width="150" />
<img src="./jamfStatus/images/healthStatus.png" alt="Health Status" width="600" />

Status changes are logged to ~/Library/Logs/jamfStatus/jamfStatus.log.  Once the log exceeds 5MB it will be zipped and a new log will be created.  A maximum of 10 zipped log files are retained.  Sample log data:

```
Thu Sep 17 20:24:30 Jamf Cloud Critical Issue Alert
Thu Sep 17 20:24:30 Please be aware there is a major issue that may affect your Jamf Cloud instance.
Thu Sep 17 20:24:30    eu-central-1: JCDS: Major Outage
Thu Sep 17 20:24:30    Jamf Cloud Distribution Service (JCDS): Major Outage

Thu Sep 17 20:25:30 Jamf Cloud Minor Issue Alert
Thu Sep 17 20:25:30 Please be aware there is a minor issue that may affect your Jamf Cloud instance.
Thu Sep 17 20:25:30    Compute Services - US: Degraded Performance
Thu Sep 17 20:25:30    Database Services - US: Degraded Performance

Thu Sep 17 20:27:30 Notice
Thu Sep 17 20:27:30 Jamf Cloud: All systems go.
```
<br>

## Help
The Help menu links to this page and to GitHub issues, and shows the app version. jamfStatus updated by Russell Collis.

## Login Item
Ensure notifications are not missed. The installer package adds a LaunchAgent (/Library/LaunchAgents/com.jamf.cloudmonitor.plist) so jamfStatus starts automatically at login for all users. If you installed the app by copying it, add it to Settings --> General --> Login Items & Extensions instead.

To stop jamfStatus launching at login, remove the LaunchAgent:

```
sudo launchctl bootout gui/$(id -u)/com.jamf.cloudmonitor
sudo rm /Library/LaunchAgents/com.jamf.cloudmonitor.plist
```
<img src="./jamfStatus/images/loginItem.png" alt="Login Items" width="660" /><br>


## Notifications for the following will be displayed:

* &lt;certType&gt; Certificate Expired
* Cloud Identity Provider Certificate Expired
* &lt;certType&gt; Certificate Expiring in &lt;days&gt; days
* Cloud Identity Provider Certificate Expiring in &lt;validDays&gt; Days
* Scripts contain invalid references to /usr/sbin/jamf
* Extension attributes contain invalid references to /usr/sbin/jamf
* Policies contain invalid references to /usr/sbin/jamf
* Multiple policies have a management account password configuration that is not recommended
* A policy has a management account password configuration that is not recommended
* A configured management account feature is not recommended
* Volume Purchasing Location &lt;name&gt; Expiring In &lt;days&gt; days
* Volume Purchasing Location &lt;name&gt; Expired
* Volume Purchasing Server Token Revoked for the location &lt;name&gt;
* Automated Device Enrollment Instance &lt;name&gt; Expiring In &lt;days&gt; days
* Automated Device Enrollment Instance &lt;name&gt; Expired
* PreStage imaging and Autorun imaging requires a Jamf Pro user account with the Use PreStage Imaging and Autorun Imaging privilege.
* &lt;name&gt; updates inventory on all computers at recurring check-in. This may cause stability issues.
* &lt;softwareTitleName&gt; v&lt;latestVersion&gt; is available
* &lt;softwareTitleName&gt; has an extension attribute requiring attention
* Device Enrollment instance out of date with Apple’s Terms and Conditions.
* Sync failed. The associated Automated Device Enrollment instance is out of date with Apple’s Terms and Conditions. The updated agreement must be accepted to sync information. See your Apple School Manager instance to accept the updated agreement.
* &lt;appName&gt; is no longer available for device-assigned managed distribution and any device assignments have been disabled for this app.
* There was an error configuring &lt;hclName&gt; Healthcare Listener on &lt;jsamName&gt;
* Port number of &lt;hclName&gt; Healthcare Listener is invalid on &lt;jsamName&gt;
* Verification of SSL certificates is disabled
* &lt;jsamName&gt; Infrastructure Manager instance has not checked in with Jamf Pro.
* Device Count Exceeded
* Unable to send inventory information to Microsoft Intune
* Unable to connect to Microsoft Intune
* Integration disabled
* Third-Party Signing Certificate Expired
* Third-Party Signing Certificate Expiring in &lt;days&gt; Days
* Third-Party Signing Certificate Expiring Today
* LDAP Server Configuration Error
* Verification status for the &lt;serverName&gt; LDAP Proxy Server Connection
* Verification Status for the &lt;serverName&gt; LDAP Proxy Server Connection
* &lt;userName&gt;'s Managed Apple ID does not match the Managed Apple ID reported in Apple School Manager.
* The &lt;maid&gt; Managed Apple ID is used by multiple users.
* The Jamf Pro JSS Built-in Certificate Authority is set to expire soon.
* The Jamf Pro JSS Built-in Certificate Authority is expired.
* The Jamf Pro JSS Built-in Certificate Authority has been successfully renewed.
* The Jamf Pro JSS Built-in Certificate Authority renewal process failed.
* Unable to connect to APNs because the push certificate was revoked. Navigate to Global Management &gt; Push Certificates and renew the certificate or generate a new one.
* Connection to the APN Service Failed. Could not connect to the APNs server. The server is down or network is unreachable.
* Jamf Protect &lt;latestVersion&gt; Now Available
* Jamf Connect &lt;latestVersion&gt; Now Available
* Major Update for Jamf Connect Now Available (Jamf Connect &lt;latestVersion&gt;)
* Device Compliance Connection Interrupted
* Conditional Access Connection Interrupted
