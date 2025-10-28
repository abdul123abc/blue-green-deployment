#!/bin/bash
echo "🚀 COMPLETE BLUE/GREEN DEPLOYMENT VALIDATION"
echo "============================================"
echo "IP: 54.235.57.25"
echo ""
# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_status() { echo -e "${BLUE}[INFO]${NC} $1"; }
print_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }

# Reset environment
reset_services() {
    print_status "Resetting services..."
    curl -X POST "http://localhost:8081/chaos/stop" > /dev/null 2>&1
    curl -X POST "http://localhost:8082/chaos/stop" > /dev/null 2>&1
    sleep 3
}

# Helper function to make HTTP requests with timeout and error handling
make_request() {
    local url=$1
    local timeout=${2:-5}
    local response
    local status_code
    
    response=$(timeout $timeout curl -s -w "%{http_code}" -I "$url" 2>/dev/null | tail -1)
    status_code=$?
    
    if [ $status_code -eq 124 ]; then
        echo "timeout"
        return 1
    elif [ $status_code -ne 0 ]; then
        echo "error"
        return 1
    else
        echo "$response"
        return 0
    fi
}

# Test 1: Active/Backup Configuration
test_active_backup() {
    echo -e "\n${BLUE}=== TEST 1: ACTIVE/BACKUP CONFIGURATION ===${NC}"
    reset_services
    print_status "Testing baseline routing (should be 100% Blue)..."
    blue_count=0
    total_requests=10
    
    for i in $(seq 1 $total_requests); do
        response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
        pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
        status=$(echo "$response" | head -1 | cut -d' ' -f2)
        
        if [ -z "$status" ]; then
            status="000"
        fi
        
        echo "  Request $i: HTTP $status (Pool: ${pool:-unknown})"
        if [ "$pool" = "blue" ]; then
            ((blue_count++))
        fi
        sleep 0.3
    done
    
    blue_percentage=$((blue_count * 100 / total_requests))
    echo "Results: $blue_count/$total_requests requests to Blue ($blue_percentage%)"
    
    if [ $blue_count -eq 10 ]; then
        print_success "✅  Blue is active, Green is backup (100% traffic to Blue)"
        return 0
    else
        print_error "❌  Not true active/backup - traffic is load balancing"
        return 1
    fi
}

# Test 2: Auto-Failover on Errors
test_error_failover() {
    echo -e "\n${BLUE}=== TEST 2: AUTO-FAILOVER ON ERRORS ===${NC}"
    reset_services
    print_status "Activating error mode on Blue..."
    curl -X POST "http://localhost:8081/chaos/start?mode=error" > /dev/null 2>&1
    sleep 2
    
    print_status "Testing failover to Green (15 requests)..."
    failed_requests=0
    success_count=0
    green_count=0
    
    for i in $(seq 1 15); do
        response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
        status=$(echo "$response" | head -1 | cut -d' ' -f2)
        pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
        
        if [ "$status" = "200" ]; then
            echo "  Request $i: ✅  HTTP 200 (Pool: ${pool:-unknown})"
            ((success_count++))
            if [ "$pool" = "green" ]; then
                ((green_count++))
            fi
        else
            echo "  Request $i: ❌  HTTP ${status:-unknown} (Pool: ${pool:-unknown})"
            ((failed_requests++))
        fi
        sleep 0.3
    done
    
    print_status "Stopping chaos..."
    curl -X POST "http://localhost:8081/chaos/stop" > /dev/null 2>&1
    
    # Results
    echo -e "\n${YELLOW}--- ERROR FAILOVER RESULTS ---${NC}"
    echo "Total requests: 15"
    echo "Successful: $success_count"
    echo "Failed: $failed_requests"
    echo "Routed to Green: $green_count"
    
    if [ $failed_requests -eq 0 ] && [ $green_count -gt 0 ]; then
        print_success "✅  Auto-failover working: Zero failed requests, switched to Green"
        return 0
    else
        print_error "❌  Failover issue: $failed_requests failed requests"
        return 1
    fi
}

# Test 3: Auto-Failover on Timeouts
test_timeout_failover() {
    echo -e "\n${BLUE}=== TEST 3: AUTO-FAILOVER ON TIMEOUTS ===${NC}"
    reset_services
    print_status "Activating timeout mode on Blue..."
    curl -X POST "http://localhost:8081/chaos/start?mode=timeout" > /dev/null 2>&1
    sleep 2
    
    print_status "Testing timeout failover (8 requests)..."
    failed_requests=0
    success_count=0
    
    for i in $(seq 1 8); do
        echo -n "  Request $i: "
        start_time=$(date +%s%N)
        
        if timeout 10 curl -s http://localhost:8080/version > /dev/null 2>&1; then
            end_time=$(date +%s%N)
            duration=$(echo "scale=2; ($end_time - $start_time) / 1000000000" | bc)
            response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
            pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
            echo "✅  Success in ${duration}s (Pool: ${pool:-unknown})"
            ((success_count++))
        else
            echo "❌  Timeout or error"
            ((failed_requests++))
        fi
        sleep 1
    done
    
    print_status "Stopping timeout chaos..."
    curl -X POST "http://localhost:8081/chaos/stop" > /dev/null 2>&1
    
    echo -e "\n${YELLOW}--- TIMEOUT FAILOVER RESULTS ---${NC}"
    echo "Total requests: 8"
    echo "Successful: $success_count"
    echo "Failed: $failed_requests"
    
    if [ $failed_requests -eq 0 ]; then
        print_success "✅  Timeout failover working: Zero failed requests"
        return 0
    else
        print_error "❌  Timeout failover issue: $failed_requests failed requests"
        return 1
    fi
}

# Test 4: Header Preservation
test_header_preservation() {
    echo -e "\n${BLUE}=== TEST 4: HEADER PRESERVATION ===${NC}"
    reset_services
    print_status "Testing header preservation..."
    headers_ok=0
    
    for i in $(seq 1 5); do
        echo "Request $i:"
        response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
        x_app_pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
        x_release_id=$(echo "$response" | grep "X-Release-Id" | cut -d' ' -f2 | tr -d '\r' | head -1)
        
        if [ -n "$x_app_pool" ] && [ -n "$x_release_id" ]; then
            echo "  X-App-Pool: $x_app_pool"
            echo "  X-Release-Id: $x_release_id"
            ((headers_ok++))
        else
            echo "  ❌  Headers missing"
        fi
        sleep 0.5
    done
    
    if [ $headers_ok -eq 5 ]; then
        print_success "✅  Headers preserved: X-App-Pool and X-Release-Id"
        return 0
    else
        print_error "❌  Header preservation issue"
        return 1
    fi
}

# Test 5: Direct Chaos Testing
test_direct_chaos() {
    echo -e "\n${BLUE}=== TEST 5: DIRECT CHAOS TESTING ===${NC}"
    reset_services
    print_status "Testing direct access to Blue (8081)..."
    blue_normal=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8081/version 2>/dev/null)
    echo "  Blue normal: HTTP ${blue_normal:-unknown}"
    
    print_status "Activating chaos on Blue directly..."
    chaos_start=$(curl -s -X POST "http://localhost:8081/chaos/start?mode=error" 2>/dev/null)
    echo "  Chaos start: ${chaos_start:-no response}"
    sleep 1
    
    blue_chaos=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8081/version 2>/dev/null)
    echo "  Blue during chaos: HTTP ${blue_chaos:-unknown}"
    
    print_status "Stopping chaos on Blue..."
    chaos_stop=$(curl -s -X POST "http://localhost:8081/chaos/stop" 2>/dev/null)
    echo "  Chaos stop: ${chaos_stop:-no response}"
    sleep 1
    
    blue_recovered=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8081/version 2>/dev/null)
    echo "  Blue recovered: HTTP ${blue_recovered:-unknown}"
    
    if [ "$blue_normal" = "200" ] && [ "$blue_chaos" = "500" ] && [ "$blue_recovered" = "200" ]; then
        print_success "✅  Direct chaos testing working"
        return 0
    else
        print_error "❌  Direct chaos testing issue"
        return 1
    fi
}

# Test 6: Zero Failed Requests
test_zero_failed_requests() {
    echo -e "\n${BLUE}=== TEST 6: ZERO FAILED REQUESTS ===${NC}"
    reset_services
    print_status "Activating error mode on Blue..."
    curl -X POST "http://localhost:8081/chaos/start?mode=error" > /dev/null 2>&1
    sleep 2
    
    print_status "Making 20 rapid requests during chaos..."
    failed_count=0
    
    for i in $(seq 1 20); do
        status=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/version 2>/dev/null)
        if [ "$status" = "200" ]; then
            echo -n "✅  "
        else
            echo -n "❌  "
            ((failed_count++))
        fi
        sleep 0.1
    done
    echo ""
    
    print_status "Stopping chaos..."
    curl -X POST "http://localhost:8081/chaos/stop" > /dev/null 2>&1
    
    echo -e "\n${YELLOW}--- ZERO FAILED REQUESTS RESULTS ---${NC}"
    echo "Total requests: 20"
    echo "Failed requests: $failed_count"
    
    if [ $failed_count -eq 0 ]; then
        print_success "✅  ZERO failed client requests during chaos!"
        return 0
    else
        print_error "❌  $failed_count requests failed during chaos"
        return 1
    fi
}

# Test 7: Recovery Test
test_recovery() {
    echo -e "\n${BLUE}=== TEST 7: RECOVERY TEST ===${NC}"
    print_status "Testing service recovery after chaos..."
    reset_services
    
    # Verify initial state
    response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
    initial_pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
    echo "Initial pool: ${initial_pool:-unknown}"
    
    # Activate and deactivate chaos
    curl -X POST "http://localhost:8081/chaos/start?mode=error" > /dev/null 2>&1
    sleep 2
    curl -X POST "http://localhost:8081/chaos/stop" > /dev/null 2>&1
    sleep 3
    
    # Test recovery
    recovery_ok=0
    for i in $(seq 1 5); do
        response=$(curl -s -I http://localhost:8080/version 2>/dev/null)
        pool=$(echo "$response" | grep "X-App-Pool" | cut -d' ' -f2 | tr -d '\r' | head -1)
        status=$(echo "$response" | head -1 | cut -d' ' -f2)
        
        echo "Request $i: HTTP ${status:-unknown} (Pool: ${pool:-unknown})"
        if [ "$status" = "200" ]; then
            ((recovery_ok++))
        fi
        sleep 0.5
    done
    
    if [ $recovery_ok -eq 5 ]; then
        print_success "✅  Services recovered properly after chaos"
        return 0
    else
        print_error "❌  Recovery issue after chaos"
        return 1
    fi
}

# Main execution
main() {
    echo "Starting comprehensive Blue/Green deployment validation..."
    echo "This will test ALL requirements from the task specification."
    echo ""
    
    # Check if required commands are available
    if ! command -v curl &> /dev/null; then
        print_error "curl is required but not installed. Please install curl."
        exit 1
    fi
    
    if ! command -v timeout &> /dev/null; then
        print_error "timeout is required but not installed. Please install coreutils."
        exit 1
    fi
    
    # Run all tests
    test_active_backup
    test1=$?
    test_error_failover
    test2=$?
    test_timeout_failover
    test3=$?
    test_header_preservation
    test4=$?
    test_direct_chaos
    test5=$?
    test_zero_failed_requests
    test6=$?
    test_recovery
    test7=$?
    
    # Final summary
    echo -e "\n${GREEN}=================================================${NC}"
    echo -e "${GREEN}🎯 FINAL VALIDATION RESULTS${NC}"
    echo -e "${GREEN}=================================================${NC}"
    
    total_tests=7
    passed_tests=0
    [ $test1 -eq 0 ] && ((passed_tests++))
    [ $test2 -eq 0 ] && ((passed_tests++))
    [ $test3 -eq 0 ] && ((passed_tests++))
    [ $test4 -eq 0 ] && ((passed_tests++))
    [ $test5 -eq 0 ] && ((passed_tests++))
    [ $test6 -eq 0 ] && ((passed_tests++))
    [ $test7 -eq 0 ] && ((passed_tests++))
    
    echo "Tests passed: $passed_tests/$total_tests"
    echo ""
    
    # Requirement checklist
    echo "REQUIREMENTS CHECKLIST:"
    echo "======================"
    echo "Blue active by default: $([ $test1 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Green as backup: $([ $test1 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Auto-failover on errors: $([ $test2 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Auto-failover on timeouts: $([ $test3 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Header preservation: $([ $test4 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Direct chaos testing: $([ $test5 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Zero failed client requests: $([ $test6 -eq 0 ] && echo "✅" || echo "❌")"
    echo "Proper recovery: $([ $test7 -eq 0 ] && echo "✅" || echo "❌")"
    echo ""
    
    if [ $passed_tests -eq $total_tests ]; then
        print_success "🎉 ALL REQUIREMENTS MET! Blue/Green deployment is fully compliant!"
    else
        print_warning "⚠️  Some requirements not met. Check the failed tests above."
        echo "Failed tests: $((total_tests - passed_tests))"
    fi
    
    echo ""
    print_status "Deployment accessible at: http://54.235.57.25:8080"
}

# Run the main function
main "$@"
