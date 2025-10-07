#!/bin/bash
# MCP Server Cleanup Script
# Safely terminate orphaned MCP server processes

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

show_help() {
    cat << EOF
${BLUE}MCP Server Cleanup Script${NC}

Usage: ./stop_all_mcp.sh [OPTION]

Options:
    -a, --all           Kill ALL MCP servers (including active sessions)
    -o, --orphaned      Kill only orphaned MCP servers (safe, recommended)
    -l, --list          List all MCP servers and their parent processes
    -p, --parent PID    Kill MCP servers from specific parent PID
    -h, --help          Show this help message

Examples:
    ./stop_all_mcp.sh -l                  # List all MCP servers
    ./stop_all_mcp.sh -o                  # Kill orphaned servers only
    ./stop_all_mcp.sh -p 12782            # Kill servers from Claude PID 12782
    ./stop_all_mcp.sh -a                  # Kill ALL MCP servers (nuclear option)

${YELLOW}Recommended:${NC} Use -o (orphaned) to clean up old servers without affecting active Claude sessions
EOF
}

list_mcp_servers() {
    echo -e "${BLUE}=== Active MCP Servers ===${NC}"
    echo ""
    
    # Find all Claude instances
    CLAUDE_PIDS=$(ps aux | grep -E "Claude.app.*MacOS/Claude$|claude-code" | grep -v grep | awk '{print $2}')
    
    if [ -n "$CLAUDE_PIDS" ]; then
        echo -e "${GREEN}Active Claude/Claude Code instances:${NC}"
        echo "$CLAUDE_PIDS" | while read pid; do
            ps -p $pid -o pid,ppid,comm,start | tail -1
        done
        echo ""
    else
        echo -e "${YELLOW}No active Claude instances found${NC}"
        echo ""
    fi
    
    # Find all MCP servers
    echo -e "${BLUE}All MCP Server Processes:${NC}"
    ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | \
        awk '{printf "PID:%-6s PPID:%-6s CMD:%s %s %s %s\n", $2, $3, $8, $9, $10, $11}'
    
    echo ""
    
    # Count orphaned
    ORPHANED_COUNT=$(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | \
        awk -v pids="$CLAUDE_PIDS" 'BEGIN{split(pids,a," ")} {
            is_child=0; 
            for(i in a) if($3==a[i]) is_child=1; 
            if(!is_child && $3!=1) print $2
        }' | wc -l | tr -d ' ')
    
    echo -e "${YELLOW}Total MCP servers: $(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | wc -l | tr -d ' ')${NC}"
    echo -e "${RED}Orphaned servers (safe to kill): $ORPHANED_COUNT${NC}"
}

kill_all_mcp() {
    echo -e "${RED}WARNING: Killing ALL MCP servers (including active sessions)${NC}"
    read -p "Are you sure? This will affect running Claude instances. (y/N): " confirm
    
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo "Cancelled."
        exit 0
    fi
    
    MCP_PIDS=$(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | awk '{print $2}')
    
    if [ -z "$MCP_PIDS" ]; then
        echo "No MCP servers found."
        exit 0
    fi
    
    echo "Killing processes..."
    echo "$MCP_PIDS" | xargs kill -TERM 2>/dev/null || true
    sleep 2
    
    # Force kill any survivors
    SURVIVORS=$(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | awk '{print $2}')
    if [ -n "$SURVIVORS" ]; then
        echo "Force killing resistant processes..."
        echo "$SURVIVORS" | xargs kill -KILL 2>/dev/null || true
    fi
    
    echo -e "${GREEN}Done. Killed $(echo "$MCP_PIDS" | wc -l | tr -d ' ') MCP servers.${NC}"
}

kill_orphaned_mcp() {
    echo -e "${BLUE}Finding orphaned MCP servers...${NC}"
    
    # Find all Claude instances
    CLAUDE_PIDS=$(ps aux | grep -E "Claude.app.*MacOS/Claude$|claude-code" | grep -v grep | awk '{print $2}')
    
    if [ -z "$CLAUDE_PIDS" ]; then
        echo -e "${YELLOW}No active Claude instances found. All MCP servers are orphaned.${NC}"
        read -p "Kill all MCP servers? (y/N): " confirm
        if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
            echo "Cancelled."
            exit 0
        fi
        kill_all_mcp
        exit 0
    fi
    
    # Find orphaned processes (PPID not in CLAUDE_PIDS and not reparented to PID 1)
    ORPHANED_PIDS=$(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | \
        awk -v pids="$CLAUDE_PIDS" 'BEGIN{split(pids,a," ")} {
            is_child=0; 
            for(i in a) if($3==a[i]) is_child=1; 
            if(!is_child && $3!=1) print $2
        }')
    
    if [ -z "$ORPHANED_PIDS" ]; then
        echo -e "${GREEN}No orphaned MCP servers found. All servers are attached to active Claude instances.${NC}"
        exit 0
    fi
    
    COUNT=$(echo "$ORPHANED_PIDS" | wc -l | tr -d ' ')
    echo -e "${YELLOW}Found $COUNT orphaned MCP servers${NC}"
    echo ""
    
    echo "Orphaned processes:"
    echo "$ORPHANED_PIDS" | while read pid; do
        ps -p $pid -o pid,ppid,comm,start 2>/dev/null | tail -1 || echo "PID $pid (already dead)"
    done
    echo ""
    
    read -p "Kill these orphaned servers? (Y/n): " confirm
    if [ "$confirm" = "n" ] || [ "$confirm" = "N" ]; then
        echo "Cancelled."
        exit 0
    fi
    
    echo "Killing orphaned processes..."
    echo "$ORPHANED_PIDS" | xargs kill -TERM 2>/dev/null || true
    sleep 2
    
    # Force kill any survivors
    SURVIVORS=$(echo "$ORPHANED_PIDS" | while read pid; do ps -p $pid -o pid= 2>/dev/null; done)
    if [ -n "$SURVIVORS" ]; then
        echo "Force killing resistant processes..."
        echo "$SURVIVORS" | xargs kill -KILL 2>/dev/null || true
    fi
    
    echo -e "${GREEN}Done. Killed $COUNT orphaned MCP servers.${NC}"
}

kill_by_parent() {
    PARENT_PID=$1
    
    if ! ps -p $PARENT_PID > /dev/null 2>&1; then
        echo -e "${RED}Error: Parent PID $PARENT_PID does not exist${NC}"
        exit 1
    fi
    
    echo -e "${BLUE}Finding MCP servers spawned by PID $PARENT_PID...${NC}"
    
    CHILD_PIDS=$(ps -ef | grep -E "node.*(mcp|server\.js|server\.ts)" | grep -v grep | \
        awk -v ppid="$PARENT_PID" '$3==ppid {print $2}')
    
    if [ -z "$CHILD_PIDS" ]; then
        echo "No MCP servers found for parent PID $PARENT_PID"
        exit 0
    fi
    
    COUNT=$(echo "$CHILD_PIDS" | wc -l | tr -d ' ')
    echo -e "${YELLOW}Found $COUNT MCP servers from parent $PARENT_PID${NC}"
    echo ""
    
    echo "$CHILD_PIDS" | while read pid; do
        ps -p $pid -o pid,ppid,comm,start | tail -1
    done
    echo ""
    
    read -p "Kill these servers? (Y/n): " confirm
    if [ "$confirm" = "n" ] || [ "$confirm" = "N" ]; then
        echo "Cancelled."
        exit 0
    fi
    
    echo "Killing processes..."
    echo "$CHILD_PIDS" | xargs kill -TERM 2>/dev/null || true
    sleep 2
    
    # Force kill survivors
    SURVIVORS=$(echo "$CHILD_PIDS" | while read pid; do ps -p $pid -o pid= 2>/dev/null; done)
    if [ -n "$SURVIVORS" ]; then
        echo "Force killing resistant processes..."
        echo "$SURVIVORS" | xargs kill -KILL 2>/dev/null || true
    fi
    
    echo -e "${GREEN}Done. Killed $COUNT MCP servers.${NC}"
}

# Main script
case "${1:-}" in
    -h|--help)
        show_help
        ;;
    -l|--list)
        list_mcp_servers
        ;;
    -a|--all)
        kill_all_mcp
        ;;
    -o|--orphaned)
        kill_orphaned_mcp
        ;;
    -p|--parent)
        if [ -z "$2" ]; then
            echo -e "${RED}Error: Parent PID required${NC}"
            echo "Usage: ./stop_all_mcp.sh -p <PID>"
            exit 1
        fi
        kill_by_parent "$2"
        ;;
    "")
        show_help
        echo ""
        echo -e "${YELLOW}No option specified. Use -l to list servers, -o to clean orphaned servers.${NC}"
        ;;
    *)
        echo -e "${RED}Unknown option: $1${NC}"
        show_help
        exit 1
        ;;
esac
