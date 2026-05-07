from flask import Flask, request, jsonify
# Assuming you use PyJWT for token handling
import jwt 
import os

# NOTE: Add this to your main Flask application file (e.g., app.py or routes.py)
# This implements the endpoint required for Supabase Edge Function identity verification.

app = Flask(__name__)

# You should have these configured in your Flask app already
SECRET_KEY = os.environ.get('SECRET_KEY', 'your-flask-secret-key')
ALGORITHM = 'HS256'

@app.route('/api/verify', methods=['POST'])
def verify_token():
    """
    Verifies the Flask JWT sent in the Authorization header.
    Used by Supabase Edge Functions to prevent identity spoofing.
    """
    auth_header = request.headers.get('Authorization')
    
    if not auth_header or not auth_header.startswith('Bearer '):
        return jsonify({"valid": False, "message": "Missing or invalid Authorization header"}), 401
    
    token = auth_header.split(" ")[1]
    
    try:
        # 1. Decode and validate the token
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        
        # 2. Extract employee identity
        # Adjust these keys based on your actual JWT payload structure
        emp_id = payload.get('emp_id') or payload.get('sub')
        emp_name = payload.get('name') or payload.get('full_name')
        
        if not emp_id:
            return jsonify({"valid": False, "message": "Token payload missing identity"}), 401
            
        # 3. Return success to Supabase
        return jsonify({
            "valid": true,
            "emp_id": emp_id,
            "name": emp_name
        }), 200
        
    except jwt.ExpiredSignatureError:
        return jsonify({"valid": False, "message": "Token has expired"}), 401
    except jwt.InvalidTokenError:
        return jsonify({"valid": False, "message": "Invalid token"}), 401
    except Exception as e:
        return jsonify({"valid": False, "message": str(e)}), 500
