from sklearn.linear_model import LinearRegression
import numpy as np, joblib
X = np.array([[0,0],[1,1],[2,1],[3,2],[4,2],[5,3]], dtype=float)
y = 2*X[:,0] + 3*X[:,1] + 1
m = LinearRegression().fit(X, y)
joblib.dump(m, "/work/model.joblib")
print("Wrote /work/model.joblib")
