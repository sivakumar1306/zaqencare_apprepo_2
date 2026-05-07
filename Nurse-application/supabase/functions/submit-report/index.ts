import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { getEmployeeDetails, insertReport } from "./db.ts";
import { sendEmail } from "./email.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

serve(async (req) => {
  // 1) Handle CORS
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const { report_type, emp_id, data } = await req.json();

    console.log(`🚀 New Report Submission: ${report_type} for Employee ${emp_id}`);

    // 2) Validate basic fields
    if (!report_type || !emp_id || !data) {
      throw new Error("Missing required fields: report_type, emp_id, or data");
    }

    // 3) Map report_type to table name
    let tableName = "";
    let reportTitle = "";
    
    switch (report_type) {
      case "injury":
        tableName = "injury_reports";
        reportTitle = "Employee Injury/Illness Report";
        break;
      case "incident":
        tableName = "incident_reports";
        reportTitle = "Incident Report";
        break;
      case "hazard":
        tableName = "hazard_near_miss_reports";
        reportTitle = "Hazard / Near Miss Report";
        break;
      default:
        throw new Error(`Invalid report_type: ${report_type}`);
    }

    // 4) Verify Employee and get Supervisor info
    const empDetails = await getEmployeeDetails(emp_id);
    if (!empDetails) {
      throw new Error(`Employee with ID ${emp_id} not found.`);
    }

    // 5) Insert into Database
    // Ensure emp_id is set in the data payload
    const finalData = { ...data, emp_id };
    await insertReport(tableName, finalData);

    // 6) Send Email Notification
    if (empDetails.supervisor_email) {
      const emailSubject = `${reportTitle} Submitted - ${empDetails.full_name}`;
      
      // Extract signature URL if present in data
      const sigUrl = data.reporter_signature?.url || data.signature_url || data.employee_signature?.url;

      const emailText = `
        A new ${reportTitle} has been submitted.
        
        Reporter: ${empDetails.full_name}
        Employee ID: ${empDetails.emp_id}
        Date: ${new Date().toLocaleString()}
        ${sigUrl ? `Signature: ${sigUrl}` : ""}
        
        Please log in to the admin dashboard to review the full details.
      `.trim();

      await sendEmail(empDetails.supervisor_email, emailSubject, emailText);
    } else {
      console.warn(`⚠️ No supervisor email found for employee ${emp_id}. Email not sent.`);
    }

    return new Response(JSON.stringify({ ok: true }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
      status: 200,
    });

  } catch (err) {
    console.error("❌ Submit Report Error:", err);
    return new Response(
      JSON.stringify({ ok: false, error: err instanceof Error ? err.message : String(err) }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
        status: 200, // Returning 200 but with ok: false as per requirement
      }
    );
  }
});
