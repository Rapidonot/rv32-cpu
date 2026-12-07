# count.sh FROM TO - count, and spell one number out
i=$1
while [ $i -le $2 ]; do
    if [ $i -eq 3 ]; then
        echo three
    else
        echo $i
    fi
    i=$((i + 1))
done
