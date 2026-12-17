import Link from 'next/link'

export const metadata = { title: 'Privacy policy' }

// Public page (no login): Google's OAuth consent screen links to it. Keep it factual and in step with
// update 0019 (src/lib/integrations/google, supabase/migrations/0019_*).
export default function PrivacyPage() {
  return (
    <main className="legal">
      <h1>Privacy policy</h1>
      <p className="muted">Smart Time &amp; Leave Assistant — last updated 17 December 2026</p>

      <p>
        Smart Time &amp; Leave Assistant is a work tool that your organisation uses for timesheets, leave
        requests and approvals. This page explains what the optional <strong>Google Calendar connection</strong> does
        with your data. Your organisation&apos;s System Administrator is responsible for the application and
        is your contact for any privacy question or request.
      </p>

      <h2>What the Google Calendar connection is</h2>
      <p>
        Each employee can choose to connect their <em>own</em> Google Calendar from My Profile. The connection is
        optional. Timesheets work the same way without it.
      </p>

      <h2>What access we ask Google for</h2>
      <ul>
        <li>
          <strong>Read-only access to calendar events</strong> (the Google scope <code>calendar.events.readonly</code>),
          plus your Google account e-mail address so the app can show which account is connected.
        </li>
        <li>The app cannot create, change, move or delete anything in your calendar.</li>
      </ul>

      <h2>What data we read and store</h2>
      <ul>
        <li>
          When you press <em>Get suggestions</em> on My Timesheet, the app reads the meetings of that one day from your
          primary calendar: title, start and end time, whether you accepted, and the event ID.
        </li>
        <li>
          It does <strong>not</strong> request attendee e-mail addresses, descriptions, locations, meeting links or attachments.
        </li>
        <li>
          Each meeting becomes a <em>suggestion</em> that only you can see. Nothing becomes a timesheet entry unless you
          press Accept, and nothing is ever submitted for approval automatically.
        </li>
        <li>
          Your Google access and refresh tokens are stored encrypted on the server, in tables that browsers cannot read.
        </li>
      </ul>

      <h2>How the data is used</h2>
      <p>
        Only to suggest draft timesheet entries to you. Calendar data is not sold, shared with advertisers, used to
        build profiles, or used to train AI models. The suggestions are produced by fixed rules inside the application,
        with no external AI service.
      </p>

      <h2>Who can see it</h2>
      <p>
        Only you. Your calendar connection and suggestions are protected by database access rules so that managers,
        project managers, HR, executives and other employees cannot see them. When you accept a suggestion it becomes
        a normal timesheet entry, which is visible to the people who normally review your timesheets.
      </p>

      <h2>Disconnecting and deleting</h2>
      <ul>
        <li>
          Press <em>Disconnect</em> in My Profile at any time. The app revokes its access with Google and deletes your stored
          tokens and your pending or dismissed suggestions. Future imports stop immediately.
        </li>
        <li>Timesheet entries you already accepted are kept, because they are part of your work record.</li>
        <li>You can also remove access from your Google Account&apos;s security settings under third-party access.</li>
      </ul>

      <h2>Google API Services User Data Policy</h2>
      <p>
        The use and transfer of information received from Google APIs to any other app will adhere to the{' '}
        <a href="https://developers.google.com/terms/api-services-user-data-policy" rel="noopener noreferrer">
          Google API Services User Data Policy
        </a>
        , including the Limited Use requirements.
      </p>

      <h2>Questions</h2>
      <p>Please contact your organisation&apos;s System Administrator.</p>

      <p className="legal-back"><Link href="/login">Back to sign in</Link></p>
    </main>
  )
}
